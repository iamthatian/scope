//! Native hosts send only changed roots after the initial projection. The
//! session owns the live Loro tree. A spare tree follows its accepted frontier
//! and is discarded on any failed mutation, including projection mismatch.
use super::{EditorSession, EditorTreeReplica};
use haru_model::editor_v3::{normalize, validate, DocumentV3, MarkKind, Node, PositionMap};
use haru_model::Result;
use loro::{CommitOptions, ExportMode, TreeParentId};
use std::borrow::Cow;

pub(super) struct PendingPublication {
    operation: String,
    revision: u64,
    staged: EditorTreeReplica,
    target: DocumentV3,
    history: Vec<HistoryEntry>,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct HistoryEntry {
    tx_id: String,
    record: super::NativeRecord,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativePublication {
    base_revision: u64,
    replay_token: Option<String>,
    start: usize,
    removed: Vec<Node>,
    inserted: Vec<Node>,
    /// Only needed when installing a different host snapshot.
    input: Option<DocumentV3>,
    #[serde(default)]
    history: Vec<HistoryEntry>,
}

// Prove that validation of this window alone suffices. Node and native line
// IDs stay unchanged. New inline object IDs require global validation.
fn content_only(old: &mut [Node], new: &[Node]) -> bool {
    old.len() == new.len()
        && old.iter_mut().zip(new).all(|(a, b)| {
            if a == b {
                return true;
            }
            if let (Some(x), Some(y)) = (a.text_content_mut(), b.text_content()) {
                if y.marks
                    .iter()
                    .any(|m| matches!(m.kind, MarkKind::Object { .. }))
                {
                    return false;
                }
                x.clone_from(y);
            } else if let (Some(x), Some(y)) = (a.children_mut(), b.children()) {
                if !content_only(x, y) {
                    return false;
                }
            }
            a == b
        })
}

impl EditorSession {
    pub fn prepare_publications(&mut self) -> Result<DocumentV3> {
        let doc = self.project()?;
        self.native_source = Some((self.replica.doc.oplog_vv(), doc.clone()));
        self.native_staging = Some(self.publication_stage()?);
        Ok(doc)
    }

    fn publication_stage(&mut self) -> Result<EditorTreeReplica> {
        let live = &self.replica.doc;
        if let Some(spare) = self.native_staging.take() {
            if live.oplog_vv() == spare.doc.oplog_vv() {
                return Ok(spare);
            }
            let updates = live
                .export(ExportMode::Updates {
                    from: Cow::Owned(spare.doc.oplog_vv()),
                })
                .map_err(haru_model::Error::replica)?;
            spare
                .doc
                .import(&updates)
                .map_err(haru_model::Error::replica)?;
            if spare.doc.oplog_vv() != live.oplog_vv() {
                return Err("Native staging diverged".into());
            }
            return Ok(spare);
        }
        let doc = live.fork();
        doc.set_peer_id(live.peer_id())
            .map_err(haru_model::Error::replica)?;
        Ok(EditorTreeReplica::from_loro_doc(doc))
    }

    pub fn publication_pending(&self) -> bool {
        self.pending_publication.is_some()
    }

    pub fn prepare_native_publication(
        &mut self,
        operation: &str,
        expected: u64,
        expected_document: u64,
        delta: NativePublication,
    ) -> Result<Option<PositionMap>> {
        if self.publication_pending()
            || !self.native_history
            || self.can_undo()
            || self.can_redo()
            || self.group_open
            || operation.is_empty()
            || self.accepted_operations.contains(operation)
            || self.pending_replay.as_ref().map(|r| &r.token) != delta.replay_token.as_ref()
            || self.revision != expected
            || expected >= u64::MAX - u64::from(self.replay_pending())
            || self.native_document_revision() != expected_document
            || delta.base_revision == u64::MAX
            || delta.base_revision < expected_document
            || (delta.input.is_none()
                && self.native_document_revision.is_some()
                && delta.base_revision != expected_document)
        {
            return Err("Stale or invalid native publication".into());
        }
        let mut ids = std::collections::HashSet::new();
        for entry in &delta.history {
            self.validate_native_record(&entry.tx_id, &entry.record)?;
            if !ids.insert(&entry.tx_id) {
                return Err("Duplicate publication history id".into());
            }
        }
        // A structural command may already have installed its roots. Its
        // native inverse still needs the same host acknowledgement.
        let history_only =
            !delta.history.is_empty() && delta.removed.is_empty() && delta.inserted.is_empty();
        let end = delta
            .start
            .checked_add(delta.removed.len())
            .ok_or("Invalid native range")?;
        let range = delta.start..end;
        let reset = delta.input.is_some();
        let mut target = match delta.input {
            Some(doc) => {
                validate(&doc)?;
                doc
            }
            None => match self.native_source.take() {
                Some((frontier, doc)) if frontier == self.replica.doc.oplog_vv() => doc,
                _ => self.project()?,
            },
        };
        if target.nodes.get(range.clone()) != Some(delta.removed.as_slice()) {
            return Err("Stale native roots".into());
        }
        let mut before = delta.removed;
        let after = DocumentV3::new(delta.inserted);
        let inserted = after.nodes.len();
        let staged = self.publication_stage()?;
        let map = if !reset && !before.is_empty() && content_only(&mut before, &after.nodes) {
            validate(&after)?;
            let roots = staged.tree.children(TreeParentId::Root).unwrap_or_default();
            let ids = roots.get(range.clone()).ok_or("Invalid native range")?;
            let mut map = PositionMap::default();
            staged.write_native_content(ids, &after.nodes, &mut map)?;
            staged
                .doc
                .commit_with(CommitOptions::new().origin(crate::editor_tree::EDITOR_ORIGIN));
            let mut slice = DocumentV3::new(staged.read_v3_nodes(ids)?);
            normalize(&mut slice);
            if slice != after {
                return Err("Native content projection mismatch".into());
            }
            target.nodes.splice(range, after.nodes);
            Some(map)
        } else {
            target.nodes.splice(range.clone(), after.nodes);
            if reset {
                staged.load_v3(&target)?;
                if staged.project_v3()? != target {
                    return Err("Native projection mismatch".into());
                }
            } else if !history_only {
                validate(&target)?;
                staged.splice_native_roots(range, &target, inserted)?;
            }
            None
        };
        self.pending_publication = Some(PendingPublication {
            operation: operation.to_owned(),
            revision: delta.base_revision + u64::from(!history_only),
            history: delta.history,
            staged,
            target,
        });
        Ok(map)
    }

    pub fn finish_native_publication(
        &mut self,
        operation: &str,
        expected: u64,
        expected_document: u64,
        accepted: bool,
    ) -> Result<Vec<String>> {
        if self.revision != expected
            || self.native_document_revision() != expected_document
            || !self
                .pending_publication
                .as_ref()
                .is_some_and(|p| p.operation == operation)
        {
            return Err("Unknown or stale publication".into());
        }
        let PendingPublication {
            operation,
            revision,
            staged,
            target,
            history,
        } = self.pending_publication.take().unwrap();
        if !accepted {
            return Ok(Vec::new());
        }
        self.native_source = Some((staged.doc.oplog_vv(), target));
        let mut undo = Self::undo_manager(&staged, &self.policy);
        undo.add_exclude_origin_prefix(crate::editor_tree::EDITOR_ORIGIN);
        self.undo = undo;
        self.native_staging = Some(std::mem::replace(&mut self.replica, staged));
        self.accepted_operations.insert(operation);
        self.revision += 1;
        self.native_document_revision = Some(revision);
        Ok(history
            .into_iter()
            .map(|entry| self.append_native_record(entry.tx_id, entry.record))
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use haru_model::editor_v3::{InlineMark, MarkKind};
    use serde_json::json;

    #[test]
    fn native_publication_preserves_mixed_roots_and_converges() {
        let mut doc = haru_model::editor_v3::migrate_from_v2(&json!([
            {"id":"h","kind":"heading","text":"Heading\n","marks":[{"kind":"heading","start":0,"length":7,"value":"1"}],"objects":[]},
            {"id":"t","kind":"table","text":"\u{fffc}","marks":[],"objects":[{
                "id":"table","offset":0,"kind":"table","table":{"alignments":["l"],"header":{"cells":[{"text":"Col","runs":[]}]},
                "rows":[{"cells":[{"text":"cell","runs":[]}]}]}}]}
        ])).unwrap();
        doc.nodes.push(
            serde_json::from_value(json!({"id":"drawing","kind":"drawing","attachment":"asset"}))
                .unwrap(),
        );
        let count = if cfg!(debug_assertions) { 30 } else { 1000 };
        doc.nodes
            .extend((0..count).map(|i| Node::paragraph(format!("p{i}"), "a".repeat(85))));
        let mut session = EditorSession::with_document("doc", 1, &doc).unwrap();
        session.use_native_history();
        assert_eq!(session.prepare_publications().unwrap(), doc);
        let mut peer = session.fork(2);
        let start = count / 2;
        let mut timings = [const { Vec::new() }; 5];
        let mut rev = 0;
        for round in 0..if cfg!(debug_assertions) { 4 } else { 60 } {
            let before = doc.nodes[start].clone();
            let mut typed = before.clone();
            typed.text_content_mut().unwrap().text.push('한');
            let mut marked = typed.clone();
            marked.text_content_mut().unwrap().marks.push(InlineMark {
                start: 0,
                length: 3,
                kind: MarkKind::Bold,
            });
            let split = Node::paragraph(format!("new{round}"), "x");
            for (i, (len, inserted)) in [
                (1, vec![typed.clone()]),
                (1, vec![marked.clone()]),
                (1, vec![marked.clone(), split.clone()]),
                (2, vec![split, marked.clone()]),
                (2, vec![before]),
            ]
            .into_iter()
            .enumerate()
            {
                let removed = doc
                    .nodes
                    .splice(start..start + len, inserted.clone())
                    .collect();
                let delta = NativePublication {
                    base_revision: rev,
                    replay_token: None,
                    start,
                    removed,
                    inserted,
                    input: None,
                    history: Vec::new(),
                };
                let begin = std::time::Instant::now();
                let map = session
                    .prepare_native_publication(&format!("op{rev}"), rev, rev, delta)
                    .unwrap();
                session
                    .finish_native_publication(&format!("op{rev}"), rev, rev, true)
                    .unwrap();
                timings[i].push(begin.elapsed().as_micros());
                if i == 0 {
                    assert_eq!(map.unwrap().transforms.len(), 1);
                } else if i == 1 {
                    assert!(map.unwrap().transforms.is_empty());
                }
                rev += 1;
            }
        }
        for (name, mut times) in ["typing", "mark", "split", "move", "join"]
            .into_iter()
            .zip(timings)
        {
            let first = times[0];
            times.sort_unstable();
            eprintln!(
                "{name}: first {first} us, median {} us, max {} us",
                times[times.len() / 2],
                times.last().unwrap()
            );
        }
        assert_eq!(session.project().unwrap(), doc);
        peer.import_remote(&session.export_updates_since(&peer).unwrap())
            .unwrap();
        assert_eq!(peer.project().unwrap(), doc);
    }
}
