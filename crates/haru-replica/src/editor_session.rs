//! Persistent Loro-backed editing session with selective undo/redo.
//!
//! Phase 3 of the editor undo/redo redesign: the document, a stable peer
//! identity, and a Loro `UndoManager` live for the whole editing session.
//! Semantic transactions carry an origin (separate from intent), a history
//! grouping policy, typed reversible operations, and explicit before/after
//! selection bookmarks.
//!
//! Ownership boundaries:
//! - Local editor operations commit with an `editor:<intent>` origin.
//! - Entity fields (`field:`) and system maintenance (`system:`) are excluded
//!   from the editor undo manager so `Cmd+Z` never reverts task metadata or
//!   syntax highlighting.
//! - Remote imports never enter local undo history; Loro transforms the local
//!   undo stack across incoming CRDT operations so local undo removes only the
//!   local peer's contribution.

use crate::editor_tree::{
    char_to_utf16_offset, utf16_to_char_offset, EditorTreeReplica, FIELD_ORIGIN,
};
use haru_model::editor_v3::{Affinity, DocumentV3, Selection};
use haru_model::Result;
use loro::{
    CommitOptions, LoroMap, LoroText, LoroTree, LoroValue, TreeID, TreeParentId, UndoManager,
};
use std::borrow::Cow;
use std::collections::{HashMap, HashSet};
use std::time::Instant;

mod native;
mod native_history;
mod publication;
pub use native::{DocumentStructure, NativeEdit, NodeLocation, PreparedEdit, StructuralChange};
pub use native_history::{NativeMap, NativeRecord};
pub use publication::NativePublication;

pub const SYSTEM_ORIGIN: &str = "system:";
pub const EDITOR_ORIGIN_PREFIX: &str = "editor:";

/// Where an edit came from. Kept separate from `EditorIntent`: a toolbar button
/// and a keyboard shortcut can produce the same formatting intent.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EditorOrigin {
    Keyboard,
    Toolbar,
    Menu,
    Drag,
    InputRule,
    SlashCommand,
    Paste,
    Cut,
    FindReplace,
    Ai,
    RemoteSync,
    System,
}

/// What the edit means for history grouping and replay.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EditorIntent {
    Typing,
    DeleteBackward,
    DeleteForward,
    ReplaceSelection,
    Composition,
    Formatting,
    InputRule,
    SlashCommand,
    Paste,
    Cut,
    MoveBlock,
    ResizeAttachment,
    EditTable,
    Structural,
    ReplaceAll,
    External,
}

impl EditorIntent {
    pub fn is_coalescable(self) -> bool {
        matches!(
            self,
            Self::Typing | Self::Composition | Self::DeleteBackward | Self::DeleteForward
        )
    }

    pub fn origin_tag(self) -> &'static str {
        match self {
            Self::Typing => "typing",
            Self::DeleteBackward => "delete-backward",
            Self::DeleteForward => "delete-forward",
            Self::ReplaceSelection => "replace-selection",
            Self::Composition => "composition",
            Self::Formatting => "formatting",
            Self::InputRule => "input-rule",
            Self::SlashCommand => "slash-command",
            Self::Paste => "paste",
            Self::Cut => "cut",
            Self::MoveBlock => "move-block",
            Self::ResizeAttachment => "resize-attachment",
            Self::EditTable => "edit-table",
            Self::Structural => "structural",
            Self::ReplaceAll => "replace-all",
            Self::External => "external",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HistoryPolicy {
    /// Merge adjacent edits of the same intent within the grouping interval.
    Coalesce,
    /// Always create an isolated, atomic history event.
    Isolate,
    /// Append to the currently open group regardless of intent/locality.
    AppendToCurrent,
    /// Apply without recording in editor history.
    Exclude,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SelectionAffinity {
    Upstream,
    Downstream,
}

/// Selection bookmark stored in character offsets of a specific node.
/// Offsets are mapped across incoming remote edits before replay.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SelectionBookmark {
    pub node_id: String,
    pub anchor: usize,
    pub head: usize,
    pub affinity: SelectionAffinity,
}

impl SelectionBookmark {
    pub fn caret(node_id: impl Into<String>, offset: usize) -> Self {
        Self {
            node_id: node_id.into(),
            anchor: offset,
            head: offset,
            affinity: SelectionAffinity::Downstream,
        }
    }

    pub fn range(node_id: impl Into<String>, anchor: usize, head: usize) -> Self {
        Self {
            node_id: node_id.into(),
            anchor,
            head,
            affinity: SelectionAffinity::Downstream,
        }
    }

    pub fn start(&self) -> usize {
        self.anchor.min(self.head)
    }

    pub fn end(&self) -> usize {
        self.anchor.max(self.head)
    }
}

/// A typed, reversible semantic edit.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum EditorOperation {
    InsertText {
        node_id: String,
        offset: usize,
        text: String,
    },
    DeleteText {
        node_id: String,
        offset: usize,
        len: usize,
    },
    ReplaceText {
        node_id: String,
        offset: usize,
        len: usize,
        text: String,
    },
    InsertNode {
        node_id: String,
        parent: Option<String>,
        index: usize,
        kind: String,
        level: u8,
        text: String,
        section_owner: Option<String>,
    },
    DeleteNode {
        node_id: String,
    },
    MoveNode {
        node_id: String,
        parent: Option<String>,
        index: usize,
        section_owner: Option<String>,
    },
    SplitParagraph {
        node_id: String,
        offset: usize,
        new_node_id: String,
    },
    /// Task metadata and other non-body fields. Always excluded from editor undo.
    SetEntityField {
        key: String,
        value: String,
    },
    /// Reconcile a schema-validated V3 engine result into this replica. The
    /// replica performs identity-preserving incremental updates, so the
    /// resulting Loro operations remain the single undoable history event.
    ReplaceDocument {
        document_json: String,
    },
}

/// One semantic editor transaction: typed operations + history policy +
/// selection context.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EditorTransaction {
    pub origin: EditorOrigin,
    pub intent: EditorIntent,
    pub history_policy: HistoryPolicy,
    pub operations: Vec<EditorOperation>,
    pub selection_before: SelectionBookmark,
    pub selection_after: SelectionBookmark,
}

impl EditorTransaction {
    pub fn new(
        origin: EditorOrigin,
        intent: EditorIntent,
        history_policy: HistoryPolicy,
        operations: Vec<EditorOperation>,
        selection_before: SelectionBookmark,
        selection_after: SelectionBookmark,
    ) -> Self {
        Self {
            origin,
            intent,
            history_policy,
            operations,
            selection_before,
            selection_after,
        }
    }
}

/// Result of applying, undoing, redoing, or importing an edit.
#[derive(Clone, Debug, PartialEq)]
pub struct EditorUpdate {
    pub document_id: String,
    pub document: DocumentV3,
    pub selection: Option<SelectionBookmark>,
    /// Full V3 endpoints, including distinct nodes, affinities and non-text selections.
    pub semantic_selection: Option<Selection>,
    pub recorded: bool,
    pub can_undo: bool,
    pub can_redo: bool,
    pub undo_depth: usize,
    pub redo_depth: usize,
}

/// Shared grouping policy (defaults mirror ProseMirror's 500 ms / 100 events,
/// with a 32 MiB memory budget).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EditorHistoryPolicy {
    pub grouping_interval_ms: i64,
    pub max_undo_steps: usize,
    pub max_undo_bytes: usize,
}

impl Default for EditorHistoryPolicy {
    fn default() -> Self {
        Self {
            grouping_interval_ms: 500,
            max_undo_steps: 100,
            max_undo_bytes: 32 * 1024 * 1024,
        }
    }
}

#[derive(Clone, Debug)]
enum Bookmark {
    Legacy(SelectionBookmark),
    Semantic(Selection),
}

#[derive(Clone, Debug)]
struct HistoryBookmark {
    selection_before: Bookmark,
    selection_after: Bookmark,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct EditLocation {
    node_id: String,
    offset: usize,
    removed_len: usize,
    inserted_len: usize,
}

impl EditLocation {
    fn from_ops(ops: &[EditorOperation]) -> Option<Self> {
        let first = ops.first()?;
        match first {
            EditorOperation::InsertText {
                node_id,
                offset,
                text,
            } => Some(Self {
                node_id: node_id.clone(),
                offset: *offset,
                removed_len: 0,
                inserted_len: text.chars().count(),
            }),
            EditorOperation::DeleteText {
                node_id,
                offset,
                len,
            } => Some(Self {
                node_id: node_id.clone(),
                offset: *offset,
                removed_len: *len,
                inserted_len: 0,
            }),
            EditorOperation::ReplaceText {
                node_id,
                offset,
                len,
                text,
            } => Some(Self {
                node_id: node_id.clone(),
                offset: *offset,
                removed_len: *len,
                inserted_len: text.chars().count(),
            }),
            _ => None,
        }
    }

    fn adjacent_to(&self, incoming: &EditLocation, intent: EditorIntent) -> bool {
        if self.node_id != incoming.node_id {
            return false;
        }
        match intent {
            EditorIntent::Typing | EditorIntent::Composition => {
                incoming.removed_len == 0
                    && incoming.inserted_len > 0
                    && incoming.offset == self.offset + self.inserted_len
            }
            EditorIntent::DeleteBackward => {
                incoming.inserted_len == 0
                    && incoming.removed_len > 0
                    && incoming.offset + incoming.removed_len == self.offset
            }
            EditorIntent::DeleteForward => {
                incoming.inserted_len == 0
                    && incoming.removed_len > 0
                    && incoming.offset == self.offset
            }
            _ => false,
        }
    }
}

struct PendingReplay {
    token: String,
    tx_id: String,
    undo: bool,
}

/// Authoritative editing session over one Loro document.
pub struct EditorSession {
    document_id: String,
    revision: u64,
    native_document_revision: Option<u64>,
    pending_publication: Option<publication::PendingPublication>,
    native_staging: Option<EditorTreeReplica>,
    native_source: Option<(loro::VersionVector, DocumentV3)>,
    accepted_operations: HashSet<String>,
    native_history: bool,
    typing_group: Option<String>,
    native_events: std::collections::HashMap<String, native_history::Event>,
    history_ids: Vec<String>,
    redo_history_ids: Vec<String>,
    pending_replay: Option<PendingReplay>,
    replica: EditorTreeReplica,
    undo: UndoManager,
    policy: EditorHistoryPolicy,
    undo_bookmarks: Vec<HistoryBookmark>,
    redo_bookmarks: Vec<HistoryBookmark>,
    group_open: bool,
    explicit_group: bool,
    last_intent: Option<EditorIntent>,
    last_edit: Option<EditLocation>,
    last_commit_ms: i64,
    created: Instant,
}

impl EditorSession {
    pub fn new(document_id: impl Into<String>, peer_id: u64) -> Self {
        let replica = EditorTreeReplica::new(peer_id);
        Self::finish(document_id.into(), replica, EditorHistoryPolicy::default())
    }

    pub fn with_document(
        document_id: impl Into<String>,
        peer_id: u64,
        document: &DocumentV3,
    ) -> Result<Self> {
        let replica = EditorTreeReplica::new(peer_id);
        if !document.nodes.is_empty() {
            replica.load_v3(document)?;
        }
        Ok(Self::finish(
            document_id.into(),
            replica,
            EditorHistoryPolicy::default(),
        ))
    }

    fn finish(
        document_id: String,
        replica: EditorTreeReplica,
        policy: EditorHistoryPolicy,
    ) -> Self {
        let undo = Self::undo_manager(&replica, &policy);
        Self {
            document_id,
            revision: 0,
            native_document_revision: None,
            pending_publication: None,
            native_staging: None,
            native_source: None,
            accepted_operations: HashSet::new(),
            native_history: false,
            typing_group: None,
            native_events: Default::default(),
            history_ids: Vec::new(),
            redo_history_ids: Vec::new(),
            pending_replay: None,
            replica,
            undo,
            policy,
            undo_bookmarks: Vec::new(),
            redo_bookmarks: Vec::new(),
            group_open: false,
            explicit_group: false,
            last_intent: None,
            last_edit: None,
            last_commit_ms: 0,
            created: Instant::now(),
        }
    }

    fn undo_manager(replica: &EditorTreeReplica, policy: &EditorHistoryPolicy) -> UndoManager {
        let mut undo = UndoManager::new(&replica.doc);
        undo.add_exclude_origin_prefix(FIELD_ORIGIN);
        undo.add_exclude_origin_prefix(SYSTEM_ORIGIN);
        // Grouping is decided by this session's explicit history policy, never
        // by an independent time-based merge window inside Loro.
        undo.set_merge_interval(0);
        undo.set_max_undo_steps(policy.max_undo_steps);
        undo.set_max_undo_bytes(policy.max_undo_bytes);
        undo.clear();
        undo
    }

    pub fn with_policy(mut self, policy: EditorHistoryPolicy) -> Self {
        self.undo.set_max_undo_steps(policy.max_undo_steps);
        self.undo.set_max_undo_bytes(policy.max_undo_bytes);
        self.policy = policy;
        self
    }

    pub fn document_id(&self) -> &str {
        &self.document_id
    }

    /// Native replay uses the ordered projection ledger. Exclude those same
    /// writes from Loro undo so a gesture never runs two inverses.
    pub fn use_native_history(&mut self) {
        self.native_history = true;
        self.undo
            .add_exclude_origin_prefix(crate::editor_tree::EDITOR_ORIGIN);
    }

    fn prepare_transaction(
        source: DocumentV3,
        tx: haru_model::editor_v3::Transaction,
    ) -> Result<(
        haru_model::editor_v3::EditorEngine,
        haru_model::editor_v3::TransactionResult,
    )> {
        haru_model::editor_v3::validate(&source)?;
        tx.selection_before.validate(&source)?;
        let requested = tx.selection_after.clone();
        let mut engine = haru_model::editor_v3::EditorEngine::new(source)?;
        engine.revision = tx.base_revision;
        let result = engine.dispatch(tx)?;
        if requested.is_some_and(|selection| selection != result.selection) {
            return Err("Invalid native selection after transaction".into());
        }
        Ok((engine, result))
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    /// Advances the document revision for a committed native transaction whose
    /// opaque payload is retained by the platform projection layer.
    pub fn advance_external_revision(&mut self, expected: u64) -> Result<u64> {
        if self.revision != expected || expected == u64::MAX {
            return Err(haru_model::Error::Invalid(format!(
                "stale editor revision: expected {}, current {}",
                expected, self.revision
            )));
        }
        self.revision += 1;
        Ok(self.revision)
    }

    pub fn initialize_revision(&mut self, revision: u64) -> Result<()> {
        if self.revision != 0 || !self.history_ids.is_empty() || !self.redo_history_ids.is_empty() {
            return Err(haru_model::Error::Invalid(
                "editor session revision is already initialized".into(),
            ));
        }
        self.revision = revision;
        Ok(())
    }

    pub fn history_ids(&self) -> &[String] {
        &self.history_ids
    }

    pub fn redo_history_ids(&self) -> &[String] {
        &self.redo_history_ids
    }

    /// Records or coalesces an opaque platform payload in the authoritative
    /// history order. A merged edit must pass the current top ID.
    pub fn history_record(&mut self, tx_id: String, merge: bool) -> Result<()> {
        if tx_id.is_empty() {
            return Err(haru_model::Error::Invalid(
                "empty history transaction id".into(),
            ));
        }
        if merge {
            let Some(top) = self.history_ids.last() else {
                return Err(haru_model::Error::Invalid(
                    "cannot merge into an empty history".into(),
                ));
            };
            if top != &tx_id {
                return Err(haru_model::Error::Invalid(
                    "history merge id does not match the current top".into(),
                ));
            }
        } else if self.history_ids.contains(&tx_id) || self.redo_history_ids.contains(&tx_id) {
            return Err(haru_model::Error::Invalid(
                "history transaction id is already active".into(),
            ));
        }
        self.append_history_id(tx_id, merge);
        Ok(())
    }

    fn append_history_id(&mut self, tx_id: String, merge: bool) {
        if !merge {
            self.history_ids.push(tx_id);
        }
        for id in self.redo_history_ids.drain(..) {
            self.native_events.remove(&id);
        }
    }

    pub fn replay_pending(&self) -> bool {
        self.pending_replay.is_some()
    }

    fn validate_replay(&self, tx_id: &str, undo: bool) -> Result<()> {
        let top = if undo {
            self.history_ids.last()
        } else {
            self.redo_history_ids.first()
        };
        if top.map(String::as_str) != Some(tx_id) {
            return Err(haru_model::Error::Invalid(
                "stale history replay request".into(),
            ));
        }
        Ok(())
    }

    /// Reserve the current top while the platform applies its attributed
    /// inverse. No session lock is held across the native callback.
    pub fn prepare_replay(&mut self, token: &str, tx_id: &str, undo: bool) -> Result<()> {
        if token.is_empty() || self.replay_pending() || self.revision == u64::MAX {
            return Err("Cannot reserve history replay".into());
        }
        self.validate_replay(tx_id, undo)?;
        self.pending_replay = Some(PendingReplay {
            token: token.to_owned(),
            tx_id: tx_id.to_owned(),
            undo,
        });
        Ok(())
    }

    pub fn finish_replay(&mut self, token: &str, applied: bool) -> Result<Option<String>> {
        let pending = self
            .pending_replay
            .as_ref()
            .filter(|p| p.token == token)
            .ok_or("Invalid replay token")?;
        let moved = if applied {
            let tx_id = pending.tx_id.clone();
            Some(self.move_history(&tx_id, pending.undo)?)
        } else {
            None
        };
        self.pending_replay = None;
        Ok(moved)
    }

    fn move_history(&mut self, tx_id: &str, undo: bool) -> Result<String> {
        self.validate_replay(tx_id, undo)?;
        self.close_native_group();
        if undo {
            let id = self.history_ids.pop().expect("validated history top");
            self.redo_history_ids.insert(0, id.clone());
            Ok(id)
        } else {
            let id = self.redo_history_ids.remove(0);
            self.history_ids.push(id.clone());
            Ok(id)
        }
    }

    pub fn history_undo(&mut self, expected_tx_id: &str) -> Result<String> {
        self.move_history(expected_tx_id, true)
    }

    pub fn history_redo(&mut self, expected_tx_id: &str) -> Result<String> {
        self.move_history(expected_tx_id, false)
    }

    pub fn history_drop(&mut self, ids: &[String]) {
        for id in ids {
            self.native_events.remove(id);
        }
        self.history_ids.retain(|id| !ids.contains(id));
        self.redo_history_ids.retain(|id| !ids.contains(id));
    }

    pub fn history_clear(&mut self) {
        self.native_events.clear();
        self.history_ids.clear();
        self.redo_history_ids.clear();
    }

    /// Applies a full V3 engine transaction through the persistent replica.
    /// The engine validates and maps the semantic transaction first. Its
    /// resulting document is then reconciled into the Loro tree under the
    /// replica session's one undo group.
    pub fn apply_engine_transaction(
        &mut self,
        tx: haru_model::editor_v3::Transaction,
    ) -> Result<EditorUpdate> {
        use haru_model::editor_v3::{Step, TransactionOrigin};
        if self.native_history || self.explicit_group {
            return Err(
                "Cannot mix semantic edits with platform or explicit history groups".into(),
            );
        }
        if tx.base_revision != self.revision || self.revision == u64::MAX {
            return Err("Stale editor revision".into());
        }
        if matches!(
            tx.origin,
            TransactionOrigin::Remote | TransactionOrigin::Undo | TransactionOrigin::Redo
        ) {
            return Err("Use import_remote, undo or redo for non-local transactions".into());
        }
        let before = tx.selection_before.clone();
        let typing = match tx.steps.as_slice() {
            [Step::ReplaceText {
                node_id,
                start,
                removed_len: 0,
                text,
            }] if tx.origin == TransactionOrigin::NativeTyping && !text.is_empty() => {
                Some(EditLocation {
                    node_id: node_id.0.clone(),
                    offset: *start,
                    removed_len: 0,
                    inserted_len: text.encode_utf16().count(),
                })
            }
            _ => None,
        };
        let group = tx
            .history_group
            .clone()
            .filter(|id| !id.is_empty() && typing.is_some());
        let source = self.project()?;
        let (engine, result) = Self::prepare_transaction(source.clone(), tx)?;
        let mut update = if source == engine.doc {
            self.close_group();
            self.update(None, false)
        } else {
            // Preflight the exact reconciliation before opening a Loro history
            // group. Only a local commit on the live document is undoable.
            self.stage_reconciliation(&engine.doc, EditorTreeReplica::load_v3)?;
            let now = self.now_ms();
            let merge = self.group_open
                && group.is_some()
                && self.typing_group == group
                && now - self.last_commit_ms <= self.policy.grouping_interval_ms
                && self
                    .last_edit
                    .as_ref()
                    .zip(typing.as_ref())
                    .is_some_and(|(prev, next)| prev.adjacent_to(next, EditorIntent::Typing))
                && matches!(self.undo_bookmarks.last(), Some(HistoryBookmark { selection_after:Bookmark::Semantic(sel), .. }) if *sel == before);
            if !merge {
                self.close_group();
            }
            self.open_group()?;
            self.replica.load_v3(&engine.doc)?;
            self.redo_bookmarks.clear();
            if merge {
                if let Some(last) = self.undo_bookmarks.last_mut() {
                    last.selection_after = Bookmark::Semantic(result.selection.clone());
                }
            } else {
                self.undo_bookmarks.push(HistoryBookmark {
                    selection_before: Bookmark::Semantic(before),
                    selection_after: Bookmark::Semantic(result.selection.clone()),
                });
            }
            let evicted = self.undo_bookmarks.len().saturating_sub(self.undo_depth());
            self.undo_bookmarks.drain(..evicted);
            self.typing_group = group;
            self.last_edit = typing;
            self.last_intent = None;
            self.last_commit_ms = now;
            if self.typing_group.is_none() {
                self.close_group();
            }
            self.update(None, true)
        };
        self.revision = result.revision;
        update.semantic_selection = Some(result.selection);
        Ok(update)
    }

    pub fn policy(&self) -> &EditorHistoryPolicy {
        &self.policy
    }

    pub fn can_undo(&self) -> bool {
        self.undo.can_undo()
    }

    pub fn can_redo(&self) -> bool {
        self.undo.can_redo()
    }

    pub fn undo_depth(&self) -> usize {
        self.undo.undo_count()
    }

    pub fn redo_depth(&self) -> usize {
        self.undo.redo_count()
    }

    pub fn used_history_bytes(&self) -> usize {
        self.undo.used_bytes()
    }

    pub fn project(&self) -> Result<DocumentV3> {
        self.replica.project_v3()
    }

    fn now_ms(&self) -> i64 {
        self.created.elapsed().as_millis() as i64
    }

    /// Creates a same-document replica with a different stable peer identity.
    pub fn fork(&self, peer_id: u64) -> Self {
        let replica = self.replica.fork(peer_id);
        Self::finish(self.document_id.clone(), replica, self.policy.clone())
    }

    /// Explicit group boundary (`group_start()`). Every transaction until
    /// `end_explicit_group()` merges into one atomic history item.
    pub fn begin_explicit_group(&mut self) -> Result<()> {
        self.close_group();
        self.undo
            .group_start()
            .map_err(haru_model::Error::replica)?;
        self.group_open = true;
        self.explicit_group = true;
        Ok(())
    }

    pub fn end_explicit_group(&mut self) {
        self.explicit_group = false;
        self.close_group();
    }

    /// Selection movement closes an active coalescing group without creating an
    /// undo event of its own.
    pub fn note_selection_boundary(&mut self) {
        if !self.explicit_group {
            self.close_group();
        }
    }

    /// `closeHistory()` equivalent.
    pub fn close_history(&mut self) {
        if !self.explicit_group {
            self.close_group();
        }
    }

    fn open_group(&mut self) -> Result<()> {
        if !self.group_open {
            self.undo
                .group_start()
                .map_err(haru_model::Error::replica)?;
            self.group_open = true;
        }
        Ok(())
    }

    fn close_group(&mut self) {
        self.typing_group = None;
        if self.group_open {
            self.undo.group_end();
            self.group_open = false;
        }
    }

    fn can_coalesce(
        &self,
        tx: &EditorTransaction,
        incoming: &Option<EditLocation>,
        now_ms: i64,
    ) -> bool {
        if !self.group_open || self.explicit_group {
            return false;
        }
        if !tx.intent.is_coalescable() {
            return false;
        }
        if self.last_intent != Some(tx.intent) {
            return false;
        }
        if now_ms - self.last_commit_ms > self.policy.grouping_interval_ms {
            return false;
        }
        match (&self.last_edit, incoming) {
            (Some(previous), Some(next)) => previous.adjacent_to(next, tx.intent),
            _ => false,
        }
    }

    /// Applies one semantic transaction using the session's monotonic clock.
    pub fn apply(&mut self, tx: EditorTransaction) -> Result<EditorUpdate> {
        let now = self.now_ms();
        self.apply_at(tx, now)
    }

    /// Applies one semantic transaction with an explicit monotonic timestamp
    /// (milliseconds) so grouping intervals are deterministic in tests.
    pub fn apply_at(&mut self, tx: EditorTransaction, now_ms: i64) -> Result<EditorUpdate> {
        if tx.operations.is_empty() {
            return Ok(self.update(Some(tx.selection_after), false));
        }

        // Entity field edits never participate in editor history.
        let mut field_ops = Vec::new();
        let mut editor_ops = Vec::new();
        for op in tx.operations.iter() {
            if matches!(op, EditorOperation::SetEntityField { .. }) {
                field_ops.push(op.clone());
            } else {
                editor_ops.push(op.clone());
            }
        }
        for op in &field_ops {
            if let EditorOperation::SetEntityField { key, value } = op {
                self.replica.set_entity_field(key, value);
            }
        }
        if editor_ops.is_empty() {
            return Ok(self.update(Some(tx.selection_after), false));
        }

        self.validate_ops(&editor_ops)?;
        if self.typing_group.is_some() {
            self.close_group();
        }

        if tx.history_policy == HistoryPolicy::Exclude {
            self.close_group();
            self.apply_ops(&editor_ops)?;
            self.replica
                .doc
                .commit_with(CommitOptions::new().origin(SYSTEM_ORIGIN));
            return Ok(self.update(Some(tx.selection_after), false));
        }

        let incoming = EditLocation::from_ops(&editor_ops);
        let merge = if self.explicit_group {
            true
        } else {
            match tx.history_policy {
                HistoryPolicy::Isolate => false,
                HistoryPolicy::Coalesce => self.can_coalesce(&tx, &incoming, now_ms),
                HistoryPolicy::AppendToCurrent => self.group_open,
                HistoryPolicy::Exclude => unreachable!(),
            }
        };
        if !merge {
            self.close_group();
            self.open_group()?;
        } else {
            self.open_group()?;
        }

        let previous_undo = self.undo.undo_count();
        self.apply_ops(&editor_ops)?;
        let tag = format!("{}{}", EDITOR_ORIGIN_PREFIX, tx.intent.origin_tag());
        self.replica
            .doc
            .commit_with(CommitOptions::new().origin(&tag));

        self.reconcile_after_commit(&tx, previous_undo);
        if tx.history_policy == HistoryPolicy::Isolate && !self.explicit_group {
            self.close_group();
        }
        self.last_commit_ms = now_ms;
        Ok(self.update(Some(tx.selection_after), true))
    }

    fn reconcile_after_commit(&mut self, tx: &EditorTransaction, previous_undo: usize) {
        let undo_count = self.undo.undo_count();
        let redo_count = self.undo.redo_count();
        self.redo_bookmarks.truncate(redo_count);
        let bookmark = HistoryBookmark {
            selection_before: Bookmark::Legacy(tx.selection_before.clone()),
            selection_after: Bookmark::Legacy(tx.selection_after.clone()),
        };
        if undo_count > previous_undo {
            // The previous group's first push was a no-op; start cleanly.
            self.undo_bookmarks.truncate(previous_undo);
            while self.undo_bookmarks.len() + 1 < undo_count {
                self.undo_bookmarks.push(bookmark.clone());
            }
            self.undo_bookmarks.push(bookmark);
            self.last_intent = Some(tx.intent);
            self.last_edit = EditLocation::from_ops(&tx.operations);
        } else if undo_count == previous_undo && undo_count > 0 {
            // Merged into the open history item: keep its original
            // before-selection, advance the after-selection.
            if let Some(last) = self.undo_bookmarks.last_mut() {
                last.selection_after = Bookmark::Legacy(tx.selection_after.clone());
            }
            if self.last_intent.is_none() {
                self.last_intent = Some(tx.intent);
            }
            self.last_edit = EditLocation::from_ops(&tx.operations);
        } else if undo_count < self.undo_bookmarks.len() {
            // Stack limit evicted oldest items.
            let drop = self.undo_bookmarks.len() - undo_count;
            self.undo_bookmarks.drain(0..drop);
        }
    }

    /// Undoes one atomic history item. Returns the restored before-selection.
    pub fn undo(&mut self) -> Result<EditorUpdate> {
        self.close_group();
        let previous_undo = self.undo.undo_count();
        let changed = self.undo.undo().map_err(haru_model::Error::replica)?;
        let undo_count = self.undo.undo_count();
        let redo_count = self.undo.redo_count();
        let mut restored: Option<Bookmark> = None;
        if changed {
            // The performed item now sits at the top of the redo stack. Any
            // skipped no-effect items above it were dropped by Loro.
            let moved = if redo_count > self.redo_bookmarks.len() {
                if undo_count < previous_undo {
                    self.undo_bookmarks.get(undo_count).cloned()
                } else {
                    self.undo_bookmarks.last().cloned()
                }
            } else {
                None
            };
            if undo_count < self.undo_bookmarks.len() {
                self.undo_bookmarks.truncate(undo_count);
            }
            if let Some(item) = moved {
                restored = Some(item.selection_before.clone());
                self.redo_bookmarks.truncate(redo_count.saturating_sub(1));
                while self.redo_bookmarks.len() + 1 < redo_count {
                    self.redo_bookmarks.push(item.clone());
                }
                self.redo_bookmarks.push(item);
            }
        }
        self.undo_bookmarks.truncate(undo_count);
        self.redo_bookmarks.truncate(redo_count);
        self.group_open = false;
        self.explicit_group = false;
        self.last_intent = None;
        self.last_edit = None;
        Ok(self.replay_update(restored, changed))
    }

    /// Redoes one atomic history item. Returns the restored after-selection.
    pub fn redo(&mut self) -> Result<EditorUpdate> {
        self.close_group();
        let previous_redo = self.undo.redo_count();
        let changed = self.undo.redo().map_err(haru_model::Error::replica)?;
        let undo_count = self.undo.undo_count();
        let redo_count = self.undo.redo_count();
        let mut restored: Option<Bookmark> = None;
        if changed {
            let moved = if undo_count > self.undo_bookmarks.len() {
                if redo_count < previous_redo {
                    self.redo_bookmarks.get(redo_count).cloned()
                } else {
                    self.redo_bookmarks.last().cloned()
                }
            } else {
                None
            };
            if redo_count < self.redo_bookmarks.len() {
                self.redo_bookmarks.truncate(redo_count);
            }
            if let Some(item) = moved {
                restored = Some(item.selection_after.clone());
                self.undo_bookmarks.truncate(undo_count.saturating_sub(1));
                while self.undo_bookmarks.len() + 1 < undo_count {
                    self.undo_bookmarks.push(item.clone());
                }
                self.undo_bookmarks.push(item);
            }
        }
        self.undo_bookmarks.truncate(undo_count);
        self.redo_bookmarks.truncate(redo_count);
        self.group_open = false;
        self.explicit_group = false;
        self.last_intent = None;
        self.last_edit = None;
        Ok(self.replay_update(restored, changed))
    }

    /// Imports remote updates into the same live document. Local undo history
    /// stays valid and local selection bookmarks are mapped across the change.
    pub fn import_remote(&mut self, update: &[u8]) -> Result<EditorUpdate> {
        let frontier = self.replica.doc.oplog_vv();
        let before = flattened_texts(&self.replica.project_v3()?);
        let mut legacy = Vec::new();
        let mut points = Vec::new();
        let mut nodes = HashMap::new();
        for item in self
            .undo_bookmarks
            .iter_mut()
            .chain(&mut self.redo_bookmarks)
        {
            for bookmark in [&mut item.selection_before, &mut item.selection_after] {
                match bookmark {
                    Bookmark::Legacy(selection) => legacy.push(selection),
                    Bookmark::Semantic(Selection::Text { anchor, head }) => {
                        if nodes.is_empty() {
                            self.replica
                                .collect_existing_nodes(TreeParentId::Root, &mut nodes);
                        }
                        for point in [anchor, head] {
                            let id = point.node_id.as_str();
                            let Some(old) = before.get(id) else { continue };
                            // Upstream follows the preceding scalar, downstream the next.
                            // The upstream start of a node always stays at zero.
                            let upstream = point.affinity == Affinity::Upstream;
                            if upstream && point.offset == 0 {
                                continue;
                            }
                            let cursor = nodes.get(id).and_then(|tid| {
                                let index = utf16_to_char_offset(old, point.offset)?;
                                self.replica.text_of(*tid).get_cursor(
                                    index - usize::from(upstream),
                                    loro::cursor::Side::Right,
                                )
                            });
                            points.push((point, old, cursor));
                        }
                    }
                    Bookmark::Semantic(_) => {}
                }
            }
        }
        self.replica
            .doc
            .import(update)
            .map_err(haru_model::Error::replica)?;
        let after = flattened_texts(&self.replica.project_v3()?);
        if self.replica.doc.oplog_vv() != frontier {
            self.revision = self.revision.saturating_add(1);
        }
        for selection in legacy {
            *selection = map_bookmark(selection, &before, &after);
        }
        for (point, old, cursor) in points {
            let Some(new) = after.get(point.node_id.as_str()) else {
                continue;
            };
            if let Some(pos) = cursor.and_then(|c| self.replica.doc.get_cursor_pos(&c).ok()) {
                // A deleted scalar resolves to the gap itself, not a live predecessor.
                let advance = point.affinity == Affinity::Upstream && pos.update.is_none();
                point.offset = char_to_utf16_offset(new, pos.current.pos + usize::from(advance));
            } else {
                // A historical endpoint may be outside the current local text.
                map_semantic_point(point, old, new);
            }
        }
        // Loro may split an open group on conflicting remote changes.
        self.close_group();
        let undo_count = self.undo.undo_count();
        if undo_count > self.undo_bookmarks.len() {
            if let Some(last) = self.undo_bookmarks.last().cloned() {
                while self.undo_bookmarks.len() < undo_count {
                    self.undo_bookmarks.push(last.clone());
                }
            }
        } else {
            self.undo_bookmarks.truncate(undo_count);
        }
        let redo_count = self.undo.redo_count();
        self.redo_bookmarks.truncate(redo_count);
        Ok(self.update(None, false))
    }

    /// Exports updates the other replica has not observed yet.
    pub fn export_updates_since(&self, other: &EditorSession) -> Result<Vec<u8>> {
        self.replica
            .doc
            .export(loro::ExportMode::Updates {
                from: Cow::Owned(other.replica.doc.oplog_vv()),
            })
            .map_err(haru_model::Error::replica)
    }

    /// Bidirectional sync used by concurrency tests: neither replica loses
    /// local history, and each subsequent undo reverts only local changes.
    pub fn sync_with(&mut self, other: &mut EditorSession) -> Result<()> {
        let a_to_b = self.export_updates_since(other)?;
        let b_to_a = other.export_updates_since(self)?;
        other.import_remote(&a_to_b)?;
        self.import_remote(&b_to_a)?;
        Ok(())
    }

    pub fn entity_field(&self, key: &str) -> Option<String> {
        self.replica.entity_field(key)
    }

    fn replay_update(&mut self, restored: Option<Bookmark>, changed: bool) -> EditorUpdate {
        match restored {
            Some(Bookmark::Semantic(selection)) => {
                self.revision = self.revision.saturating_add(1);
                let mut update = self.update(None, changed);
                update.semantic_selection = Some(selection);
                update
            }
            Some(Bookmark::Legacy(selection)) => self.update(Some(selection), changed),
            None => self.update(None, changed),
        }
    }

    fn update(&self, selection: Option<SelectionBookmark>, recorded: bool) -> EditorUpdate {
        EditorUpdate {
            document_id: self.document_id.clone(),
            document: self
                .replica
                .project_v3()
                .unwrap_or_else(|_| DocumentV3::new(Vec::new())),
            selection,
            semantic_selection: None,
            recorded,
            can_undo: self.undo.can_undo(),
            can_redo: self.undo.can_redo(),
            undo_depth: self.undo.undo_count(),
            redo_depth: self.undo.redo_count(),
        }
    }

    // MARK: - Operation validation and application

    fn validate_ops(&self, ops: &[EditorOperation]) -> Result<()> {
        for op in ops {
            match op {
                EditorOperation::SetEntityField { .. } => {}
                EditorOperation::ReplaceDocument { document_json } => {
                    let document: DocumentV3 =
                        serde_json::from_str(document_json).map_err(haru_model::Error::replica)?;
                    haru_model::editor_v3::validate(&document)?;
                }
                EditorOperation::InsertText {
                    node_id,
                    offset,
                    text,
                } => {
                    let len = self.node_text_len(node_id)?;
                    if *offset > len {
                        return Err(haru_model::Error::Invalid(format!(
                            "insert offset {} beyond node {} length {}",
                            offset, node_id, len
                        )));
                    }
                    if text.is_empty() {
                        return Err(haru_model::Error::Invalid("empty insert".into()));
                    }
                }
                EditorOperation::DeleteText {
                    node_id,
                    offset,
                    len,
                } => {
                    let total = self.node_text_len(node_id)?;
                    if *len == 0 || offset.saturating_add(*len) > total {
                        return Err(haru_model::Error::Invalid(format!(
                            "delete range {}..{} beyond node {} length {}",
                            offset,
                            offset.saturating_add(*len),
                            node_id,
                            total
                        )));
                    }
                }
                EditorOperation::ReplaceText {
                    node_id,
                    offset,
                    len,
                    ..
                } => {
                    let total = self.node_text_len(node_id)?;
                    if offset.saturating_add(*len) > total {
                        return Err(haru_model::Error::Invalid(format!(
                            "replace range {}..{} beyond node {} length {}",
                            offset,
                            offset.saturating_add(*len),
                            node_id,
                            total
                        )));
                    }
                }
                EditorOperation::InsertNode { parent, .. } => {
                    if let Some(parent_id) = parent {
                        self.require_node(parent_id)?;
                    }
                }
                EditorOperation::DeleteNode { node_id } => {
                    self.require_node(node_id)?;
                }
                EditorOperation::MoveNode {
                    node_id, parent, ..
                } => {
                    self.require_node(node_id)?;
                    if let Some(parent_id) = parent {
                        self.require_node(parent_id)?;
                    }
                }
                EditorOperation::SplitParagraph {
                    node_id, offset, ..
                } => {
                    let len = self.node_text_len(node_id)?;
                    if *offset > len {
                        return Err(haru_model::Error::Invalid(format!(
                            "split offset {} beyond node {} length {}",
                            offset, node_id, len
                        )));
                    }
                }
            }
        }
        Ok(())
    }

    fn require_node(&self, node_id: &str) -> Result<TreeID> {
        find_tid(&self.replica.tree, TreeParentId::Root, node_id)
            .ok_or_else(|| haru_model::Error::Invalid(format!("unknown node {}", node_id)))
    }

    fn node_text_len(&self, node_id: &str) -> Result<usize> {
        let tid = self.require_node(node_id)?;
        Ok(self.replica.text_of(tid).len_unicode())
    }

    fn apply_ops(&self, ops: &[EditorOperation]) -> Result<()> {
        for op in ops {
            self.apply_op(op)?;
        }
        Ok(())
    }

    fn apply_op(&self, op: &EditorOperation) -> Result<()> {
        match op {
            EditorOperation::SetEntityField { key, value } => {
                self.replica.set_entity_field(key, value);
                Ok(())
            }
            EditorOperation::ReplaceDocument { document_json } => {
                let document: DocumentV3 =
                    serde_json::from_str(document_json).map_err(haru_model::Error::replica)?;
                self.replica.load_v3(&document)
            }
            EditorOperation::InsertText {
                node_id,
                offset,
                text,
            } => {
                let tid = self.require_node(node_id)?;
                self.replica
                    .text_of(tid)
                    .insert(*offset, text)
                    .map_err(haru_model::Error::replica)
            }
            EditorOperation::DeleteText {
                node_id,
                offset,
                len,
            } => {
                let tid = self.require_node(node_id)?;
                self.replica
                    .text_of(tid)
                    .delete(*offset, *len)
                    .map_err(haru_model::Error::replica)
            }
            EditorOperation::ReplaceText {
                node_id,
                offset,
                len,
                text,
            } => {
                let tid = self.require_node(node_id)?;
                let container = self.replica.text_of(tid);
                if *len > 0 {
                    container
                        .delete(*offset, *len)
                        .map_err(haru_model::Error::replica)?;
                }
                if !text.is_empty() {
                    container
                        .insert(*offset, text)
                        .map_err(haru_model::Error::replica)?;
                }
                Ok(())
            }
            EditorOperation::InsertNode {
                node_id,
                parent,
                index,
                kind,
                level,
                text,
                section_owner,
            } => {
                let parent_id = match parent {
                    Some(id) => TreeParentId::Node(self.require_node(id)?),
                    None => TreeParentId::Root,
                };
                let siblings_len = self
                    .replica
                    .tree
                    .children(parent_id)
                    .map(|v| v.len())
                    .unwrap_or(0);
                let tid = self
                    .replica
                    .tree
                    .create_at(parent_id, (*index).min(siblings_len))
                    .map_err(haru_model::Error::replica)?;
                write_node_meta(
                    &self
                        .replica
                        .tree
                        .get_meta(tid)
                        .map_err(haru_model::Error::replica)?,
                    node_id,
                    kind,
                    *level,
                    text,
                    section_owner.as_deref(),
                )?;
                Ok(())
            }
            EditorOperation::DeleteNode { node_id } => {
                let tid = self.require_node(node_id)?;
                let _ = self.replica.tree.delete(tid);
                Ok(())
            }
            EditorOperation::MoveNode {
                node_id,
                parent,
                index,
                section_owner,
            } => {
                let tid = self.require_node(node_id)?;
                let parent_id = match parent {
                    Some(id) => TreeParentId::Node(self.require_node(id)?),
                    None => TreeParentId::Root,
                };
                let siblings = self.replica.tree.children(parent_id).unwrap_or_default();
                let cur = siblings.iter().position(|&x| x == tid);
                let max_idx = if cur.is_some() {
                    siblings.len().saturating_sub(1)
                } else {
                    siblings.len()
                };
                let target = (*index).min(max_idx);
                self.replica
                    .tree
                    .mov_to(tid, parent_id, target)
                    .map_err(haru_model::Error::replica)?;
                let meta = self
                    .replica
                    .tree
                    .get_meta(tid)
                    .map_err(haru_model::Error::replica)?;
                match section_owner {
                    Some(owner) => {
                        meta.insert("section_owner", owner.as_str())
                            .map_err(haru_model::Error::replica)?;
                    }
                    None => {
                        let _ = meta.delete("section_owner");
                    }
                }
                Ok(())
            }
            EditorOperation::SplitParagraph {
                node_id,
                offset,
                new_node_id,
            } => {
                let tid = self.require_node(node_id)?;
                let container = self.replica.text_of(tid);
                let full = container.to_string();
                let suffix: String = full.chars().skip(*offset).collect();
                let suffix_len = suffix.chars().count();
                if suffix_len > 0 {
                    container
                        .delete(*offset, suffix_len)
                        .map_err(haru_model::Error::replica)?;
                }
                let parent_id = self.replica.tree.parent(tid).unwrap_or(TreeParentId::Root);
                let siblings = self.replica.tree.children(parent_id).unwrap_or_default();
                let idx = siblings
                    .iter()
                    .position(|&x| x == tid)
                    .unwrap_or(siblings.len())
                    + 1;
                let owner = read_string(
                    &self
                        .replica
                        .tree
                        .get_meta(tid)
                        .map_err(haru_model::Error::replica)?,
                    "section_owner",
                );
                let new_tid = self
                    .replica
                    .tree
                    .create_at(parent_id, idx)
                    .map_err(haru_model::Error::replica)?;
                write_node_meta(
                    &self
                        .replica
                        .tree
                        .get_meta(new_tid)
                        .map_err(haru_model::Error::replica)?,
                    new_node_id,
                    "paragraph",
                    0,
                    &suffix,
                    owner.as_deref(),
                )?;
                Ok(())
            }
        }
    }
}

fn read_string(map: &LoroMap, key: &str) -> Option<String> {
    match map.get(key) {
        Some(loro::ValueOrContainer::Value(LoroValue::String(s))) => Some(s.to_string()),
        _ => None,
    }
}

fn write_node_meta(
    meta: &LoroMap,
    node_id: &str,
    kind: &str,
    level: u8,
    text: &str,
    section_owner: Option<&str>,
) -> Result<()> {
    meta.insert("node_id", node_id)
        .map_err(haru_model::Error::replica)?;
    meta.insert("kind", kind)
        .map_err(haru_model::Error::replica)?;
    meta.insert("level", level as i64)
        .map_err(haru_model::Error::replica)?;
    if let Some(owner) = section_owner {
        meta.insert("section_owner", owner)
            .map_err(haru_model::Error::replica)?;
    }
    let container = meta
        .insert_container("text", LoroText::new())
        .map_err(haru_model::Error::replica)?;
    if !text.is_empty() {
        container
            .insert(0, text)
            .map_err(haru_model::Error::replica)?;
    }
    Ok(())
}

fn find_tid(tree: &LoroTree, parent: TreeParentId, node_id: &str) -> Option<TreeID> {
    let children = tree.children(parent)?;
    for tid in children {
        let meta = tree.get_meta(tid).ok()?;
        if read_string(&meta, "node_id").as_deref() == Some(node_id) {
            return Some(tid);
        }
        if let Some(found) = find_tid(tree, TreeParentId::Node(tid), node_id) {
            return Some(found);
        }
    }
    None
}

/// Flattened node text keyed by semantic node id, used to map selection
/// bookmarks across incoming remote edits.
fn flattened_texts(document: &DocumentV3) -> HashMap<String, String> {
    let mut out = HashMap::new();
    for node in &document.nodes {
        collect_node_text(node, &mut out);
    }
    out
}

fn collect_node_text(node: &haru_model::editor_v3::Node, out: &mut HashMap<String, String>) {
    use haru_model::editor_v3::NodeKind;
    let text: Option<String> = match &node.kind {
        NodeKind::Paragraph { content } => Some(content.text.clone()),
        NodeKind::Heading { content, .. } => Some(content.text.clone()),
        NodeKind::CodeBlock { source, .. }
        | NodeKind::Equation { source, .. }
        | NodeKind::Diagram { source, .. } => Some(source.clone()),
        _ => None,
    };
    if let Some(text) = text {
        out.insert(node.id.as_str().to_string(), text);
    }
    if let Some(children) = node.children() {
        for child in children {
            collect_node_text(child, out);
        }
    }
}

/// Diff at scalar boundaries, but keep both V3 endpoints in UTF-16 units.
fn map_semantic_point(point: &mut haru_model::editor_v3::TextPoint, old: &str, new: &str) {
    use haru_model::editor_v3::{PositionMap, PositionTransform};
    if old == new {
        return;
    }
    let prefix = old
        .chars()
        .zip(new.chars())
        .take_while(|(a, b)| a == b)
        .map(|(c, _)| c.len_utf8())
        .sum::<usize>();
    let suffix = old[prefix..]
        .chars()
        .rev()
        .zip(new[prefix..].chars().rev())
        .take_while(|(a, b)| a == b)
        .map(|(c, _)| c.len_utf8())
        .sum::<usize>();
    let mut map = PositionMap::default();
    map.push(PositionTransform::ReplaceText {
        node_id: point.node_id.clone(),
        start: old[..prefix].encode_utf16().count(),
        removed_len: old[prefix..old.len() - suffix].encode_utf16().count(),
        inserted_len: new[prefix..new.len() - suffix].encode_utf16().count(),
    });
    *point = map.map_point(point.clone());
}

fn map_offset(old: &str, new: &str, offset: usize) -> usize {
    let old_chars: Vec<char> = old.chars().collect();
    let new_chars: Vec<char> = new.chars().collect();
    let mut prefix = 0;
    let min_len = old_chars.len().min(new_chars.len());
    while prefix < min_len && old_chars[prefix] == new_chars[prefix] {
        prefix += 1;
    }
    let mut suffix = 0;
    let max_suffix = min_len - prefix;
    while suffix < max_suffix
        && old_chars[old_chars.len() - 1 - suffix] == new_chars[new_chars.len() - 1 - suffix]
    {
        suffix += 1;
    }
    if offset <= prefix {
        offset
    } else if offset >= old_chars.len() - suffix {
        let delta = new_chars.len() as isize - old_chars.len() as isize;
        (offset as isize + delta).max(0) as usize
    } else {
        // Inside a replaced span: clamp to the end of the common prefix.
        prefix
    }
}

fn map_bookmark(
    bookmark: &SelectionBookmark,
    before: &HashMap<String, String>,
    after: &HashMap<String, String>,
) -> SelectionBookmark {
    let map_point = |offset: usize| -> usize {
        match (before.get(&bookmark.node_id), after.get(&bookmark.node_id)) {
            (Some(old), Some(new)) => map_offset(old, new, offset),
            (None, Some(new)) => offset.min(new.chars().count()),
            _ => offset,
        }
    };
    SelectionBookmark {
        node_id: bookmark.node_id.clone(),
        anchor: map_point(bookmark.anchor),
        head: map_point(bookmark.head),
        affinity: bookmark.affinity,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use haru_model::editor_v3::{Node, NodeKind};

    fn doc() -> DocumentV3 {
        DocumentV3::new(vec![
            Node::paragraph("p1", "Hello"),
            Node::paragraph("p2", "World"),
        ])
    }

    #[test]
    fn opaque_history_ids_validate_order_and_move_between_stacks() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session.history_record("tx-1".into(), false).unwrap();
        session.history_record("tx-1".into(), true).unwrap();
        session.history_record("tx-2".into(), false).unwrap();
        assert_eq!(session.history_ids(), &["tx-1", "tx-2"]);
        assert!(session.history_undo("tx-1").is_err());
        assert_eq!(session.history_undo("tx-2").unwrap(), "tx-2");
        assert_eq!(session.redo_history_ids(), &["tx-2"]);
        assert_eq!(session.history_redo("tx-2").unwrap(), "tx-2");
        session.history_drop(&["tx-1".into()]);
        assert_eq!(session.history_ids(), &["tx-2"]);
        session.history_clear();
        assert!(session.history_ids().is_empty());
        assert!(session.redo_history_ids().is_empty());
    }

    #[test]
    fn semantic_history_retains_reversed_endpoints_and_boundary_across_remote_insert() {
        use haru_model::editor_v3::{
            Affinity, BoundarySide, DocumentPosition, NodeId, Step, TextPoint, Transaction,
            TransactionOrigin,
        };
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        let mut peer = session.fork(2);
        let range = |anchor_offset| Selection::Text {
            anchor: TextPoint {
                node_id: NodeId::new("p2"),
                offset: anchor_offset,
                affinity: Affinity::Upstream,
            },
            head: TextPoint {
                node_id: NodeId::new("p1"),
                offset: 1,
                affinity: Affinity::Downstream,
            },
        };
        let boundary = Selection::Boundary {
            position: DocumentPosition {
                node_id: NodeId::new("p1"),
                side: BoundarySide::After,
            },
        };
        let update = session
            .apply_engine_transaction(Transaction {
                base_revision: 0,
                origin: TransactionOrigin::Command,
                selection_before: range(4),
                selection_after: Some(boundary.clone()),
                history_group: None,
                steps: vec![Step::ReplaceText {
                    node_id: NodeId::new("p1"),
                    start: 5,
                    removed_len: 0,
                    text: "!".into(),
                }],
            })
            .unwrap();
        assert_eq!(update.semantic_selection, Some(boundary.clone()));
        peer.apply(typing("p2", 0, "🌱", 0, 1)).unwrap();
        session.sync_with(&mut peer).unwrap();
        let undone = session.undo().unwrap();
        assert_eq!(undone.semantic_selection, Some(range(6)));
        assert_eq!(text_of(&undone.document, "p2"), "🌱World");
        assert_eq!(text_of(&undone.document, "p1"), "Hello");
        assert_eq!(session.redo().unwrap().semantic_selection, Some(boundary));
        assert_eq!(session.revision(), 4);
    }

    #[test]
    fn semantic_history_maps_disjoint_remote_edits_and_deleted_anchors() {
        use haru_model::editor_v3::{NodeId, Step, TextPoint, Transaction, TransactionOrigin};
        let doc = DocumentV3::new(vec![
            Node::paragraph("p1", "Hello"),
            Node::paragraph("p2", "a🌱bcd"),
        ]);
        let mut session = EditorSession::with_document("doc", 1, &doc).unwrap();
        let mut peer = session.fork(2);
        let range = |left, right| Selection::Text {
            anchor: TextPoint {
                node_id: NodeId::new("p2"),
                offset: left,
                affinity: Affinity::Upstream,
            },
            head: TextPoint {
                node_id: NodeId::new("p2"),
                offset: right,
                affinity: Affinity::Downstream,
            },
        };
        session
            .apply_engine_transaction(Transaction {
                base_revision: 0,
                origin: TransactionOrigin::Command,
                selection_before: range(3, 3),
                selection_after: Some(range(3, 3)),
                history_group: None,
                steps: vec![Step::ReplaceText {
                    node_id: NodeId::new("p1"),
                    start: 5,
                    removed_len: 0,
                    text: "!".into(),
                }],
            })
            .unwrap();
        peer.apply(typing("p2", 5, "!", 5, 6)).unwrap();
        peer.apply(typing("p2", 2, "🚲", 2, 3)).unwrap();
        peer.apply(typing("p2", 0, "🍁", 0, 1)).unwrap();
        session.sync_with(&mut peer).unwrap();
        let undone = session.undo().unwrap();
        assert_eq!(text_of(&undone.document, "p2"), "🍁a🌱🚲bcd!");
        assert_eq!(undone.semantic_selection, Some(range(5, 7)));

        // Both tracked scalars disappear while the selection is on the redo stack.
        peer.apply(delete_backward("p2", 2, 3, 5, 2)).unwrap();
        session.sync_with(&mut peer).unwrap();
        let redone = session.redo().unwrap();
        assert_eq!(text_of(&redone.document, "p2"), "🍁acd!");
        assert_eq!(redone.semantic_selection, Some(range(3, 3)));
    }

    #[test]
    fn semantic_typing_coalesces_only_adjacent_utf16_edits_in_the_same_group() {
        use haru_model::editor_v3::{NodeId, Step, Transaction, TransactionOrigin};
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        for (rev, start, text, group) in [
            (0, 5, "🌱", "one"),
            (1, 7, "a", "one"),
            (2, 8, "b", "two"),
            (3, 1, "x", "two"),
        ] {
            session
                .apply_engine_transaction(Transaction {
                    base_revision: rev,
                    origin: TransactionOrigin::NativeTyping,
                    selection_before: Selection::caret("p1", start),
                    selection_after: None,
                    history_group: Some(group.into()),
                    steps: vec![Step::ReplaceText {
                        node_id: NodeId::new("p1"),
                        start,
                        removed_len: 0,
                        text: text.into(),
                    }],
                })
                .unwrap();
        }
        assert_eq!(session.undo_depth(), 3);
        session.undo().unwrap();
        session.undo().unwrap();
        let undone = session.undo().unwrap();
        assert_eq!(undone.document, doc());
        assert_eq!(undone.semantic_selection, Some(Selection::caret("p1", 5)));
        assert_eq!(
            session.redo().unwrap().semantic_selection,
            Some(Selection::caret("p1", 8))
        );
    }

    #[test]
    fn engine_transaction_reconciles_into_replica_with_one_revision() {
        use haru_model::editor_v3::{Selection, Step, Transaction, TransactionOrigin};
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        let tx = Transaction {
            base_revision: 0,
            steps: vec![Step::ReplaceText {
                node_id: haru_model::editor_v3::NodeId::new("p1"),
                start: 5,
                removed_len: 0,
                text: "!".into(),
            }],
            selection_before: Selection::caret("p1", 5),
            selection_after: None,
            origin: TransactionOrigin::NativeTyping,
            history_group: None,
        };
        let update = session.apply_engine_transaction(tx).unwrap();
        assert_eq!(session.revision(), 1);
        assert_eq!(text_of(&update.document, "p1"), "Hello!");
        assert_eq!(session.undo_depth(), 1);
        assert!(session
            .apply_engine_transaction(Transaction {
                base_revision: 0,
                steps: vec![],
                selection_before: Selection::caret("p1", 0),
                selection_after: None,
                origin: TransactionOrigin::NativeTyping,
                history_group: None,
            })
            .is_err());
    }

    fn text_of(document: &DocumentV3, node_id: &str) -> String {
        document
            .nodes
            .iter()
            .find(|n| n.id.as_str() == node_id)
            .map(|n| match &n.kind {
                NodeKind::Paragraph { content } => content.text.clone(),
                NodeKind::Heading { content, .. } => content.text.clone(),
                _ => String::new(),
            })
            .unwrap_or_default()
    }

    fn typing(
        node: &str,
        offset: usize,
        text: &str,
        before: usize,
        after: usize,
    ) -> EditorTransaction {
        EditorTransaction::new(
            EditorOrigin::Keyboard,
            EditorIntent::Typing,
            HistoryPolicy::Coalesce,
            vec![EditorOperation::InsertText {
                node_id: node.into(),
                offset,
                text: text.into(),
            }],
            SelectionBookmark::caret(node, before),
            SelectionBookmark::caret(node, after),
        )
    }

    fn delete_backward(
        node: &str,
        offset: usize,
        len: usize,
        before: usize,
        after: usize,
    ) -> EditorTransaction {
        EditorTransaction::new(
            EditorOrigin::Keyboard,
            EditorIntent::DeleteBackward,
            HistoryPolicy::Coalesce,
            vec![EditorOperation::DeleteText {
                node_id: node.into(),
                offset,
                len,
            }],
            SelectionBookmark::caret(node, before),
            SelectionBookmark::caret(node, after),
        )
    }

    #[test]
    fn continuous_typing_coalesces_and_pause_creates_new_event() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session.apply_at(typing("p1", 5, " ", 5, 6), 0).unwrap();
        session.apply_at(typing("p1", 6, "w", 6, 7), 100).unwrap();
        session.apply_at(typing("p1", 7, "o", 7, 8), 200).unwrap();
        assert_eq!(
            session.undo_depth(),
            1,
            "adjacent typing within 500ms coalesces"
        );
        assert_eq!(text_of(&session.project().unwrap(), "p1"), "Hello wo");

        // A pause beyond 500ms starts a separate event.
        session.apply_at(typing("p1", 8, "r", 8, 9), 900).unwrap();
        assert_eq!(session.undo_depth(), 2);
        assert_eq!(text_of(&session.project().unwrap(), "p1"), "Hello wor");

        // Undo once removes only the post-pause character.
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello wo");
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello");
        assert!(!session.can_undo());

        // Redo restores both events in order.
        session.redo().unwrap();
        let update = session.redo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello wor");
        assert!(!session.can_redo());
    }

    #[test]
    fn different_paragraphs_never_coalesce() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session.apply_at(typing("p1", 5, "!", 5, 6), 0).unwrap();
        session.apply_at(typing("p2", 5, "!", 5, 6), 0).unwrap();
        assert_eq!(
            session.undo_depth(),
            2,
            "locality closes the group immediately"
        );
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello!");
        assert_eq!(text_of(&update.document, "p2"), "World");
        session.undo().unwrap();
        assert_eq!(text_of(&session.project().unwrap(), "p1"), "Hello");
    }

    #[test]
    fn selection_movement_closes_typing_group_without_event() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session.apply_at(typing("p1", 5, "a", 5, 6), 0).unwrap();
        session.note_selection_boundary();
        session.apply_at(typing("p1", 6, "b", 6, 7), 10).unwrap();
        assert_eq!(session.undo_depth(), 2);
        assert_eq!(text_of(&session.project().unwrap(), "p1"), "Helloab");
    }

    #[test]
    fn repeated_backspace_coalesces_but_delete_after_insert_does_not() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session
            .apply_at(delete_backward("p1", 4, 1, 5, 4), 0)
            .unwrap();
        session
            .apply_at(delete_backward("p1", 3, 1, 4, 3), 60)
            .unwrap();
        assert_eq!(
            session.undo_depth(),
            1,
            "contiguous backward deletes coalesce"
        );
        assert_eq!(text_of(&session.project().unwrap(), "p1"), "Hel");

        // Insertion after deletion is a separate event.
        session.apply_at(typing("p1", 3, "x", 3, 4), 120).unwrap();
        assert_eq!(session.undo_depth(), 2);
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hel");
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello");
    }

    #[test]
    fn paste_is_isolated_from_adjacent_typing() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session
            .apply_at(
                EditorTransaction::new(
                    EditorOrigin::Keyboard,
                    EditorIntent::Typing,
                    HistoryPolicy::Coalesce,
                    vec![EditorOperation::InsertText {
                        node_id: "p1".into(),
                        offset: 5,
                        text: " ".into(),
                    }],
                    SelectionBookmark::caret("p1", 5),
                    SelectionBookmark::caret("p1", 6),
                ),
                0,
            )
            .unwrap();
        session
            .apply_at(
                EditorTransaction::new(
                    EditorOrigin::Paste,
                    EditorIntent::Paste,
                    HistoryPolicy::Isolate,
                    vec![EditorOperation::InsertText {
                        node_id: "p1".into(),
                        offset: 6,
                        text: "world".into(),
                    }],
                    SelectionBookmark::caret("p1", 6),
                    SelectionBookmark::caret("p1", 11),
                ),
                10,
            )
            .unwrap();
        session.apply_at(typing("p1", 11, "!", 11, 12), 20).unwrap();
        assert_eq!(session.undo_depth(), 3);
        // Undo typing, then paste, then the earlier typing; each step isolated.
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello world");
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello ");
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello");
    }

    #[test]
    fn structural_split_and_move_are_atomic_and_reversible() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session
            .apply_at(
                EditorTransaction::new(
                    EditorOrigin::Keyboard,
                    EditorIntent::Structural,
                    HistoryPolicy::Isolate,
                    vec![EditorOperation::SplitParagraph {
                        node_id: "p1".into(),
                        offset: 2,
                        new_node_id: "p1b".into(),
                    }],
                    SelectionBookmark::caret("p1", 2),
                    SelectionBookmark::caret("p1b", 0),
                ),
                0,
            )
            .unwrap();
        let split = session.project().unwrap();
        assert_eq!(text_of(&split, "p1"), "He");
        assert_eq!(text_of(&split, "p1b"), "llo");
        assert_eq!(session.undo_depth(), 1);

        session
            .apply_at(
                EditorTransaction::new(
                    EditorOrigin::Drag,
                    EditorIntent::MoveBlock,
                    HistoryPolicy::Isolate,
                    vec![EditorOperation::MoveNode {
                        node_id: "p2".into(),
                        parent: None,
                        index: 0,
                        section_owner: None,
                    }],
                    SelectionBookmark::caret("p2", 0),
                    SelectionBookmark::caret("p2", 0),
                ),
                10,
            )
            .unwrap();
        let moved = session.project().unwrap();
        assert_eq!(moved.nodes.first().map(|n| n.id.as_str()), Some("p2"));
        assert_eq!(session.undo_depth(), 2);

        let update = session.undo().unwrap();
        assert_eq!(
            update.document.nodes.first().map(|n| n.id.as_str()),
            Some("p1")
        );
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello");
        assert!(update.document.nodes.iter().all(|n| n.id.as_str() != "p1b"));
        session.redo().unwrap();
        assert!(session
            .project()
            .unwrap()
            .nodes
            .iter()
            .any(|n| n.id.as_str() == "p1b"));
    }

    #[test]
    fn selection_bookmarks_restore_before_and_after_context() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        let before = SelectionBookmark::range("p1", 5, 2);
        let after = SelectionBookmark::caret("p1", 9);
        session
            .apply_at(
                EditorTransaction::new(
                    EditorOrigin::Keyboard,
                    EditorIntent::Typing,
                    HistoryPolicy::Coalesce,
                    vec![EditorOperation::InsertText {
                        node_id: "p1".into(),
                        offset: 5,
                        text: " there".into(),
                    }],
                    before.clone(),
                    after.clone(),
                ),
                0,
            )
            .unwrap();
        // Moving the selection afterwards must not change what redo restores.
        session.note_selection_boundary();
        let update = session.undo().unwrap();
        assert_eq!(update.selection, Some(before));
        let update = session.redo().unwrap();
        assert_eq!(update.selection, Some(after));
    }

    #[test]
    fn entity_field_edits_are_excluded_from_editor_undo() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session
            .apply_at(typing("p1", 5, " draft", 5, 11), 0)
            .unwrap();
        session
            .apply_at(
                EditorTransaction::new(
                    EditorOrigin::Keyboard,
                    EditorIntent::Structural,
                    HistoryPolicy::Isolate,
                    vec![EditorOperation::SetEntityField {
                        key: "status".into(),
                        value: "in_progress".into(),
                    }],
                    SelectionBookmark::caret("p1", 11),
                    SelectionBookmark::caret("p1", 11),
                ),
                10,
            )
            .unwrap();
        assert_eq!(
            session.entity_field("status").as_deref(),
            Some("in_progress")
        );
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello");
        assert_eq!(
            session.entity_field("status").as_deref(),
            Some("in_progress")
        );
    }

    #[test]
    fn new_local_edit_after_undo_invalidates_redo() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session.apply_at(typing("p1", 5, " one", 5, 9), 0).unwrap();
        session.undo().unwrap();
        assert!(session.can_redo());
        session
            .apply_at(typing("p1", 5, " two", 5, 9), 600)
            .unwrap();
        assert!(!session.can_redo());
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello");
        // Redo now reproduces the new edit, never the invalidated old one.
        let update = session.redo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello two");
    }

    #[test]
    fn remote_edit_preserves_local_history_and_local_undo_keeps_remote_changes() {
        let mut mac = EditorSession::with_document("doc", 1, &doc()).unwrap();
        let mut phone = mac.fork(2);
        mac.apply_at(typing("p1", 5, " AAA", 5, 9), 0).unwrap();
        phone.apply_at(typing("p1", 5, " BBB", 5, 9), 0).unwrap();
        mac.sync_with(&mut phone).unwrap();

        // Both contributions exist after sync, and history stays usable.
        let merged = text_of(&mac.project().unwrap(), "p1");
        assert!(
            merged.contains("AAA") && merged.contains("BBB"),
            "merged={merged}"
        );
        assert_eq!(mac.undo_depth(), 1);
        assert_eq!(phone.undo_depth(), 1);

        // Mac undo removes only the Mac contribution.
        let after_undo = mac.undo().unwrap();
        let mac_text = text_of(&after_undo.document, "p1");
        assert!(!mac_text.contains("AAA"), "mac_text={mac_text}");
        assert!(
            mac_text.contains("BBB"),
            "remote edit must survive: {mac_text}"
        );
        assert!(mac.can_redo());

        // Phone's own undo removes only the phone contribution.
        let after_phone_undo = phone.undo().unwrap();
        let phone_text = text_of(&after_phone_undo.document, "p1");
        assert!(!phone_text.contains("BBB"));
        assert!(phone_text.contains("AAA"));
    }

    #[test]
    fn redo_survives_unrelated_remote_edit_and_selection_bookmark_maps() {
        let mut mac = EditorSession::with_document("doc", 1, &doc()).unwrap();
        let mut phone = mac.fork(2);
        mac.apply_at(typing("p1", 5, " world", 5, 11), 0).unwrap();
        mac.undo().unwrap();
        assert_eq!(text_of(&mac.project().unwrap(), "p1"), "Hello");

        // Phone edits both endpoints of the future restored selection.
        phone.apply_at(typing("p1", 0, ">>", 0, 2), 100).unwrap();
        mac.sync_with(&mut phone).unwrap();
        assert_eq!(text_of(&mac.project().unwrap(), "p2"), "World");
        assert!(mac.can_redo());

        let update = mac.redo().unwrap();
        let text = text_of(&update.document, "p1");
        assert!(text.contains("world"), "text={text}");
        assert!(
            text.starts_with(">>"),
            "remote prefix survives redo: {text}"
        );
        // selection_after (offset 11 in the original edit) maps to 13 after ">>".
        assert_eq!(update.selection, Some(SelectionBookmark::caret("p1", 13)));

        let update = mac.undo().unwrap();
        // selection_before (offset 5) maps to 7 after ">>".
        assert_eq!(update.selection, Some(SelectionBookmark::caret("p1", 7)));
        assert_eq!(text_of(&update.document, "p1"), ">>Hello");
    }

    #[test]
    fn explicit_group_merges_mixed_intents_atomically() {
        let mut session = EditorSession::with_document("doc", 1, &doc()).unwrap();
        session.begin_explicit_group().unwrap();
        session.apply_at(typing("p1", 5, " a", 5, 7), 0).unwrap();
        session
            .apply_at(
                EditorTransaction::new(
                    EditorOrigin::Toolbar,
                    EditorIntent::Structural,
                    HistoryPolicy::Isolate,
                    vec![EditorOperation::MoveNode {
                        node_id: "p2".into(),
                        parent: None,
                        index: 0,
                        section_owner: None,
                    }],
                    SelectionBookmark::caret("p2", 0),
                    SelectionBookmark::caret("p2", 0),
                ),
                0,
            )
            .unwrap();
        session.end_explicit_group();
        assert_eq!(
            session.undo_depth(),
            1,
            "explicit group is one history item"
        );
        let update = session.undo().unwrap();
        assert_eq!(text_of(&update.document, "p1"), "Hello");
        assert_eq!(
            update.document.nodes.first().map(|n| n.id.as_str()),
            Some("p1")
        );
    }

    #[test]
    fn history_depth_and_memory_limits_evict_oldest_events() {
        let policy = EditorHistoryPolicy {
            grouping_interval_ms: 500,
            max_undo_steps: 3,
            max_undo_bytes: 32 * 1024 * 1024,
        };
        let mut session = EditorSession::with_document("doc", 1, &doc())
            .unwrap()
            .with_policy(policy);
        for i in 0..5 {
            let offset = 5 + i;
            session
                .apply_at(
                    EditorTransaction::new(
                        EditorOrigin::Keyboard,
                        EditorIntent::Structural,
                        HistoryPolicy::Isolate,
                        vec![EditorOperation::InsertText {
                            node_id: "p1".into(),
                            offset,
                            text: i.to_string(),
                        }],
                        SelectionBookmark::caret("p1", offset),
                        SelectionBookmark::caret("p1", offset + 1),
                    ),
                    i as i64 * 1000,
                )
                .unwrap();
        }
        assert_eq!(session.undo_depth(), 3);
        assert_eq!(text_of(&session.project().unwrap(), "p1"), "Hello01234");
        while session.can_undo() {
            session.undo().unwrap();
        }
        // The three newest events are undone; the two evicted edits remain.
        assert_eq!(text_of(&session.project().unwrap(), "p1"), "Hello01");
    }

    proptest::proptest! {
        #[test]
        fn randomized_transactions_undo_all_and_redo_all(
            ops in proptest::collection::vec((0usize..2, 0u8..4, 0usize..64, 0u8..3, 0u8..4), 1..30)
        ) {
            let initial = DocumentV3::new(vec![
                Node::paragraph("p1", "alpha beta"),
                Node::paragraph("p2", "gamma delta"),
            ]);
            let mut session = EditorSession::with_document("prop", 9, &initial).unwrap();
            let start = session.project().unwrap();
            let mut now = 0i64;
            for (index, (node_idx, kind, seed, policy_seed, text_seed)) in ops.iter().enumerate() {
                now += match text_seed {
                    0 => 900,
                    _ => 80,
                };
                let node = if *node_idx == 0 { "p1" } else { "p2" };
                let document = session.project().unwrap();
                let current = text_of(&document, node);
                let chars = current.chars().count();
                let tx = match kind {
                    0 | 1 => {
                        let intent = if *kind == 0 { EditorIntent::Typing } else { EditorIntent::Structural };
                        let policy = if *kind == 0 { HistoryPolicy::Coalesce } else { HistoryPolicy::Isolate };
                        let offset = (*seed) % (chars + 1);
                        let text = format!("{}", (b'a' + (*text_seed % 26)) as char);
                        EditorTransaction::new(
                            EditorOrigin::Keyboard,
                            intent,
                            policy,
                            vec![EditorOperation::InsertText {
                                node_id: node.into(),
                                offset,
                                text: text.clone(),
                            }],
                            SelectionBookmark::caret(node, offset),
                            SelectionBookmark::caret(node, offset + 1),
                        )
                    }
                    2 => {
                        if chars == 0 {
                            EditorTransaction::new(
                                EditorOrigin::Keyboard,
                                EditorIntent::Typing,
                                HistoryPolicy::Coalesce,
                                vec![EditorOperation::InsertText {
                                    node_id: node.into(),
                                    offset: 0,
                                    text: "x".into(),
                                }],
                                SelectionBookmark::caret(node, 0),
                                SelectionBookmark::caret(node, 1),
                            )
                        } else {
                            let offset = (*seed) % chars;
                            EditorTransaction::new(
                                EditorOrigin::Keyboard,
                                EditorIntent::DeleteBackward,
                                HistoryPolicy::Coalesce,
                                vec![EditorOperation::DeleteText {
                                    node_id: node.into(),
                                    offset,
                                    len: 1,
                                }],
                                SelectionBookmark::caret(node, offset),
                                SelectionBookmark::caret(node, offset),
                            )
                        }
                    }
                    _ => {
                        let offset = (*seed) % (chars + 1);
                        EditorTransaction::new(
                            EditorOrigin::Paste,
                            EditorIntent::Paste,
                            HistoryPolicy::Isolate,
                            vec![EditorOperation::ReplaceText {
                                node_id: node.into(),
                                offset,
                                len: 0,
                                text: format!("P{}", index),
                            }],
                            SelectionBookmark::caret(node, offset),
                            SelectionBookmark::caret(node, offset + 2 + index.to_string().len()),
                        )
                    }
                };
                let _policy = policy_seed;
                session.apply_at(tx, now).unwrap();
            }
            let final_document = session.project().unwrap();
            let events = session.undo_depth();
            proptest::prop_assert!(events > 0);
            while session.can_undo() {
                session.undo().unwrap();
            }
            proptest::prop_assert_eq!(session.project().unwrap(), start);
            let redone = {
                let mut count = 0;
                while session.can_redo() {
                    session.redo().unwrap();
                    count += 1;
                }
                count
            };
            proptest::prop_assert_eq!(redone, events);
            proptest::prop_assert_eq!(session.project().unwrap(), final_document);
        }
    }

    #[test]
    fn moving_paragraph_across_heading_updates_section_owner_and_converges() {
        let start = DocumentV3::new(vec![
            Node::heading("h1", 1, "One"),
            Node::paragraph("p1", "First body"),
            Node::heading("h2", 1, "Two"),
            Node::paragraph("p2", "Second body"),
        ]);
        let mut local = EditorSession::with_document("doc", 1, &start).unwrap();
        let mut remote = local.fork(2);
        // Remote peer concurrently edits the paragraph that will move.
        remote.apply_at(typing("p2", 11, "!", 11, 12), 0).unwrap();
        let remote_update = remote.export_updates_since(&local).unwrap();

        // Local user drags p2 into h1's section (final index 2) and updates ownership.
        let tx = EditorTransaction::new(
            EditorOrigin::Drag,
            EditorIntent::MoveBlock,
            HistoryPolicy::Isolate,
            vec![EditorOperation::MoveNode {
                node_id: "p2".into(),
                parent: None,
                index: 2,
                section_owner: Some("h1".into()),
            }],
            SelectionBookmark::caret("p2", 0),
            SelectionBookmark::caret("p2", 0),
        );
        local.apply_at(tx, 10).unwrap();
        let moved = local.project().unwrap();
        let ids: Vec<&str> = moved.nodes.iter().map(|n| n.id.as_str()).collect();
        assert_eq!(ids, vec!["h1", "p1", "p2", "h2"]);
        assert_eq!(text_of(&moved, "p2"), "Second body");

        local.import_remote(&remote_update).unwrap();
        local.sync_with(&mut remote).unwrap();
        assert_eq!(local.project().unwrap(), remote.project().unwrap());
        let converged = local.project().unwrap();
        assert_eq!(
            converged
                .nodes
                .iter()
                .map(|n| n.id.as_str())
                .collect::<Vec<_>>(),
            vec!["h1", "p1", "p2", "h2"]
        );
        assert_eq!(text_of(&converged, "p2"), "Second body!");

        // Undoing the drag puts p2 back in its original section/order without
        // removing the remotely inserted character.
        local.undo().unwrap();
        let undone = local.project().unwrap();
        assert_eq!(
            undone
                .nodes
                .iter()
                .map(|n| n.id.as_str())
                .collect::<Vec<_>>(),
            vec!["h1", "p1", "h2", "p2"]
        );
        assert_eq!(text_of(&undone, "p2"), "Second body!");
    }
}
