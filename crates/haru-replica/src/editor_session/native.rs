//! Native edit preparation, projection checks and atomic publication.
use super::{EditorSession, EditorTreeReplica};
use haru_model::editor_v3::{DocumentV3, NodeId, Selection};
use haru_model::Result;
use std::collections::HashSet;

/// Sibling indexes are local to their parent, including nested containers.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NodeLocation {
    pub parent: Option<NodeId>,
    pub index: usize,
}

pub struct StructuralChange {
    pub node_id: NodeId,
    pub before: Option<NodeLocation>,
    pub after: Option<NodeLocation>,
}

#[derive(Default)]
pub struct DocumentStructure(std::collections::BTreeMap<String, NodeLocation>);

impl DocumentStructure {
    pub fn capture(doc: &DocumentV3) -> Self {
        fn visit(
            nodes: &[haru_model::editor_v3::Node],
            parent: Option<&NodeId>,
            out: &mut DocumentStructure,
        ) {
            for (index, node) in nodes.iter().enumerate() {
                out.0.insert(
                    node.id.0.clone(),
                    NodeLocation {
                        parent: parent.cloned(),
                        index,
                    },
                );
                if let Some(children) = node.children() {
                    visit(children, Some(&node.id), out);
                }
            }
        }
        let mut out = Self::default();
        visit(&doc.nodes, None, &mut out);
        out
    }

    pub fn changes(&self, doc: &DocumentV3) -> Vec<StructuralChange> {
        let next = Self::capture(doc);
        self.0
            .keys()
            .chain(next.0.keys().filter(|id| !self.0.contains_key(*id)))
            .filter_map(|id| {
                let before = self.0.get(id);
                let after = next.0.get(id);
                (before != after).then(|| StructuralChange {
                    node_id: NodeId::new(id),
                    before: before.cloned(),
                    after: after.cloned(),
                })
            })
            .collect()
    }
}

pub enum NativeEdit {
    Transaction(haru_model::editor_v3::Transaction),
    ReplaceSlice {
        base_revision: u64,
        selection: Selection,
        slice: haru_model::editor_v3::DocumentSlice,
        editable: bool,
        single_line: bool,
        allowed_resources: HashSet<String>,
        require_native_projection: bool,
    },
}

impl From<haru_model::editor_v3::Transaction> for NativeEdit {
    fn from(tx: haru_model::editor_v3::Transaction) -> Self {
        Self::Transaction(tx)
    }
}

pub struct PreparedEdit {
    pub doc: DocumentV3,
    pub result: haru_model::editor_v3::TransactionResult,
    pub before: DocumentStructure,
    pub projection: Option<(serde_json::Value, String)>,
}

impl NativeEdit {
    fn base_revision(&self) -> u64 {
        match self {
            Self::Transaction(tx) => tx.base_revision,
            Self::ReplaceSlice { base_revision, .. } => *base_revision,
        }
    }

    /// Headless previews and persistent dispatch share policy checks, identity
    /// allocation and the lossless projection gate.
    pub fn prepare(self, source: DocumentV3) -> Result<PreparedEdit> {
        use haru_model::editor_v3::{
            slice::SlicePolicy, v2::project_to_v2_derived, validate, EditorEngine,
        };
        if self.base_revision() == u64::MAX {
            return Err("Editor revision exhausted".into());
        }
        let before = DocumentStructure::capture(&source);
        let (engine, result, projection) = match self {
            Self::Transaction(tx) => {
                let (engine, result) = EditorSession::prepare_transaction(source, tx)?;
                (engine, result, None)
            }
            Self::ReplaceSlice {
                base_revision,
                selection,
                slice,
                editable,
                single_line,
                allowed_resources,
                require_native_projection,
            } => {
                validate(&source)?;
                let mut engine = EditorEngine::new(source)?;
                engine.revision = base_revision;
                let result = engine.replace_selection_with_slice(
                    &selection,
                    &slice,
                    SlicePolicy {
                        editable,
                        single_line,
                        allow_resource: &|id| allowed_resources.contains(id),
                    },
                )?;
                let projection = if require_native_projection {
                    Some(
                        project_to_v2_derived(&engine.doc)?
                            .ok_or("Cannot project this document without losing content")?,
                    )
                } else {
                    None
                };
                (engine, result, projection)
            }
        };
        Ok(PreparedEdit {
            doc: engine.doc,
            result,
            before,
            projection,
        })
    }
}

impl EditorSession {
    /// The document may advance independently of opaque native history events.
    pub fn native_document_revision(&self) -> u64 {
        self.native_document_revision.unwrap_or_default()
    }

    /// A private fork has the same peer and frontier. Only the accepted changes
    /// can ever be published, so even a partially reconciled document cannot
    /// generate compensating operations in the live log.
    pub(super) fn stage_reconciliation(
        &self,
        target: &DocumentV3,
        reconcile: impl FnOnce(&EditorTreeReplica, &DocumentV3) -> Result<()>,
    ) -> Result<EditorTreeReplica> {
        let doc = self.replica.doc.fork();
        doc.set_peer_id(self.replica.doc.peer_id())
            .map_err(haru_model::Error::replica)?;
        let staged = EditorTreeReplica::from_loro_doc(doc);
        reconcile(&staged, target)?;
        if staged.project_v3()? != *target {
            return Err("Replica projection mismatch".into());
        }
        Ok(staged)
    }

    /// The native client owns replay payloads. Publish the staged tree and its
    /// excluded undo manager together, preserving the ordered native ledger.
    pub fn dispatch_native(
        &mut self,
        operation_id: &str,
        expected: u64,
        expected_document: u64,
        input: Option<DocumentV3>,
        edit: impl Into<NativeEdit>,
    ) -> Result<PreparedEdit> {
        self.dispatch_native_using(
            operation_id,
            expected,
            expected_document,
            input,
            edit.into(),
            EditorTreeReplica::load_v3,
        )
    }

    fn dispatch_native_using(
        &mut self,
        operation_id: &str,
        expected: u64,
        expected_document: u64,
        input: Option<DocumentV3>,
        edit: NativeEdit,
        reconcile: impl FnOnce(&EditorTreeReplica, &DocumentV3) -> Result<()>,
    ) -> Result<PreparedEdit> {
        if operation_id.is_empty() || self.accepted_operations.contains(operation_id) {
            return Err("Invalid or repeated editor operation id".into());
        }
        if expected != self.revision || expected == u64::MAX || edit.base_revision() == u64::MAX {
            return Err("Stale native editor transaction".into());
        }
        if expected_document != self.native_document_revision()
            || (input.is_none()
                && self
                    .native_document_revision
                    .is_some_and(|rev| rev != edit.base_revision()))
        {
            return Err("Stale native document revision".into());
        }
        if !self.native_history || self.can_undo() || self.can_redo() || self.group_open {
            return Err("Cannot replace active semantic history with native history".into());
        }
        let source = match input {
            Some(input) => input,
            None => self.project()?,
        };
        let prepared = edit.prepare(source)?;
        let staged = self.stage_reconciliation(&prepared.doc, reconcile)?;
        let mut undo = Self::undo_manager(&staged, &self.policy);
        undo.add_exclude_origin_prefix(crate::editor_tree::EDITOR_ORIGIN);
        self.undo = undo;
        self.replica = staged;
        self.accepted_operations.insert(operation_id.to_owned());
        self.revision += 1;
        self.native_document_revision = Some(prepared.result.revision);
        Ok(prepared)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::editor_session::find_tid;
    use haru_model::editor_v3::Node;
    use loro::TreeParentId;

    fn doc() -> DocumentV3 {
        DocumentV3::new(vec![
            Node::paragraph("p1", "Hello"),
            Node::paragraph("p2", "World"),
        ])
    }

    #[test]
    fn failed_native_reconciliation_does_not_publish_even_compensating_operations() {
        use haru_model::editor_v3::{Selection, Step, Transaction, TransactionOrigin};
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session.use_native_history();
        session.history_record("a".into(), false).unwrap();
        session.history_record("b".into(), false).unwrap();
        session.history_undo("b").unwrap();
        let mut peer = session.fork(2);
        let frontier = session.replica.doc.oplog_vv();
        let empty = session.export_updates_since(&peer).unwrap();
        let mut target = doc();
        target.nodes[0] = Node::paragraph("p1", "Hello!");
        let mut tx = Transaction {
            base_revision: 0,
            origin: TransactionOrigin::Command,
            selection_before: Selection::caret("p1", 5),
            selection_after: None,
            history_group: None,
            steps: vec![Step::ReplaceText {
                node_id: haru_model::editor_v3::NodeId::new("p1"),
                start: 5,
                removed_len: 0,
                text: "!".into(),
            }],
        };
        assert!(session
            .dispatch_native_using("op", 0, 0, None, tx.clone().into(), |staged, _| {
                let tid = find_tid(&staged.tree, TreeParentId::Root, "p1").unwrap();
                staged.text_of(tid).insert(5, "!").unwrap();
                staged.doc.commit();
                assert_ne!(staged.doc.oplog_vv(), frontier);
                Err("Injected failure after first write".into())
            })
            .is_err());
        assert!(session
            .dispatch_native_using("op", 0, 0, None, tx.clone().into(), |staged, _| {
                let tid = find_tid(&staged.tree, TreeParentId::Root, "p1").unwrap();
                staged.text_of(tid).insert(5, "?").unwrap();
                staged.doc.commit();
                Ok(())
            })
            .is_err());
        assert!(session
            .dispatch_native("op", 1, 0, None, tx.clone())
            .is_err());
        assert!(session
            .dispatch_native("op", 0, 1, Some(doc()), tx.clone())
            .is_err());
        tx.steps.push(Step::DeleteNode {
            node_id: haru_model::editor_v3::NodeId::new("missing"),
        });
        assert!(session
            .dispatch_native("op", 0, 0, None, tx.clone())
            .is_err());
        assert_eq!(session.project().unwrap(), doc());
        assert_eq!(
            (session.revision(), session.native_document_revision()),
            (0, 0)
        );
        assert_eq!(session.history_ids(), &["a"]);
        assert_eq!(session.redo_history_ids(), &["b"]);
        assert_eq!((session.undo_depth(), session.redo_depth()), (0, 0));
        assert!(session.undo_bookmarks.is_empty() && session.redo_bookmarks.is_empty());
        assert_eq!(session.replica.doc.oplog_vv(), frontier);
        let updates = session.export_updates_since(&peer).unwrap();
        assert_eq!(updates, empty);
        peer.import_remote(&updates).unwrap();
        assert_eq!(peer.project().unwrap(), doc());
        assert_eq!(peer.replica.doc.oplog_vv(), frontier);
        tx.steps.pop();
        session.dispatch_native("op", 0, 0, None, tx).unwrap();
        assert_eq!(session.undo_depth(), 0);
        peer.import_remote(&session.export_updates_since(&peer).unwrap())
            .unwrap();
        assert_eq!(peer.project().unwrap(), target);
        assert_eq!(peer.replica.doc.oplog_vv(), session.replica.doc.oplog_vv());
    }
}
