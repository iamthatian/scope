//! Replay data for TextKit projections. Each event has one inverse owned by
//! this ledger. Native attributes can refer to values in a document-local cache.
//! These edits stay excluded from the semantic Loro undo manager.
use super::EditorSession;
use haru_model::Result;
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeRecord {
    view: String,
    origin: String,
    intent: String,
    policy: Policy,
    group: Option<String>,
    time: i64,
    interval: i64,
    bytes: usize,
    before: Bookmark,
    after: Bookmark,
    operation: Operation,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Policy {
    Coalesce,
    Isolate,
    AppendToCurrent,
}

/// Matches the native Codable representation. Ranges and text lengths use
/// UTF-16. Provider attributes and structural identity changes are lossless
/// replay data, never document-relative coordinates.
#[derive(Deserialize, Serialize)]
struct Position {
    offset: usize,
    #[serde(rename = "blockID", skip_serializing_if = "Option::is_none")]
    block_id: Option<String>,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
enum Bookmark {
    Text {
        anchor: Position,
        head: Position,
        affinity: String,
    },
    Block {
        id: String,
        range: [usize; 2],
    },
    TableCell {
        #[serde(flatten)]
        cell: serde_json::Map<String, Value>,
    },
    Document {},
}

#[derive(Deserialize, Serialize)]
struct Fragment {
    text: String,
    runs: Vec<Run>,
}

#[derive(Deserialize, Serialize)]
struct Run {
    range: [usize; 2],
    values: Value,
}

impl Fragment {
    fn split_off(&mut self, at: usize) -> Option<Self> {
        // Native ranges count UTF-16 units. Never round a cut inside a surrogate pair.
        let mut units = 0;
        let byte = self.text.char_indices().find_map(|(byte, c)| {
            let here = units;
            units += c.len_utf16();
            (here == at).then_some(byte)
        })?;
        let mut right = Fragment {
            text: self.text.split_off(byte),
            runs: Vec::new(),
        };
        self.runs.retain_mut(|run| {
            let [start, length] = run.range;
            let end = start.saturating_add(length);
            if end > at {
                right.runs.push(Run {
                    range: [start.saturating_sub(at), end - start.max(at)],
                    values: run.values.clone(),
                });
            }
            run.range[1] = length.min(at.saturating_sub(start));
            start < at
        });
        Some(right)
    }
}

fn split_spans(spans: &mut Vec<Span>, at: usize, gap: usize) -> Vec<Span> {
    let mut right = Vec::new();
    spans.retain_mut(|span| {
        let [start, length] = span.range;
        let end = start.saturating_add(length);
        if end > at {
            right.push(Span {
                range: [start.max(at).saturating_add(gap), end - start.max(at)],
                value: span.value.clone(),
            });
        }
        span.range[1] = length.min(at.saturating_sub(start));
        start < at
    });
    right
}

#[derive(Deserialize, Serialize)]
struct Span {
    range: [usize; 2],
    value: Option<Value>,
}

#[derive(Deserialize, Serialize)]
struct ObjectChange {
    offset: usize,
    #[serde(flatten)]
    data: serde_json::Map<String, Value>,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
enum Operation {
    ReplaceText {
        range: [usize; 2],
        removed: Fragment,
        inserted: Fragment,
        identity: Option<Value>,
    },
    SetAttributes {
        range: [usize; 2],
        key: String,
        before: Vec<Span>,
        after: Vec<Span>,
    },
    UpdateTable {
        _0: ObjectChange,
    },
    ResizeAttachment {
        _0: ObjectChange,
    },
    Batch {
        _0: Vec<Operation>,
    },
}

#[derive(Clone, Copy, Deserialize)]
pub struct NativeMap {
    start: usize,
    removed: usize,
    inserted: usize,
}

impl NativeMap {
    fn point(&self, pos: usize, follow_insertion: bool) -> usize {
        if pos < self.start || (pos == self.start && (self.removed > 0 || !follow_insertion)) {
            pos
        } else {
            pos.saturating_sub(self.removed)
                .max(self.start)
                .saturating_add(self.inserted)
        }
    }

    fn range(&self, [start, len]: &mut [usize; 2]) {
        let end = self.point(start.saturating_add(*len), *len == 0);
        *start = self.point(*start, true);
        *len = end.saturating_sub(*start);
    }

    fn overlaps(&self, [start, len]: [usize; 2]) -> bool {
        len > 0
            && self.start < start.saturating_add(len)
            && start < self.start.saturating_add(self.removed)
    }

    fn bookmark(&self, bookmark: &mut Bookmark) {
        match bookmark {
            Bookmark::Text { anchor, head, .. } => {
                anchor.offset = self.point(anchor.offset, false);
                head.offset = self.point(head.offset, false);
            }
            Bookmark::Block { range, .. } => self.range(range),
            Bookmark::TableCell { .. } | Bookmark::Document {} => {}
        }
    }

    // Commute the peer splice through the local replay. Each operation sees
    // the peer offset in its own source document, including inside batches.
    fn map_operations(&mut self, ops: &mut Vec<Operation>, undo: bool) -> Result<()> {
        let count = ops.len();
        for step in 0..count {
            let index = if undo {
                count - step - 1
            } else {
                ops.len() - (count - step)
            };
            if let Some(right) = self.map_operation(&mut ops[index], undo)? {
                // Replay the suffix first so the prefix keeps its original offset.
                ops.insert(index + usize::from(undo), right);
            }
        }
        Ok(())
    }

    fn map_operation(&mut self, op: &mut Operation, undo: bool) -> Result<Option<Operation>> {
        match op {
            Operation::ReplaceText {
                range,
                removed,
                inserted,
                identity,
            } => {
                let (source, target) = if undo {
                    (inserted, removed)
                } else {
                    (removed, inserted)
                };
                let start = range[0];
                let len = source.text.encode_utf16().count();
                let target_len = target.text.encode_utf16().count();
                if self.overlaps([start, len]) {
                    if self.removed != 0 || identity.is_some() {
                        return Err("Conflicting native replacement".into());
                    }
                    let cut = self.start - start;
                    let suffix = source
                        .split_off(cut)
                        .ok_or("Invalid native UTF-16 boundary")?;
                    if !undo {
                        range[1] = cut;
                    }
                    let empty = Fragment {
                        text: String::new(),
                        runs: Vec::new(),
                    };
                    let offset = self.start.saturating_add(self.inserted);
                    self.start = start.saturating_add(target_len);
                    let (removed, inserted) = if undo {
                        (empty, suffix)
                    } else {
                        (suffix, empty)
                    };
                    return Ok(Some(Operation::ReplaceText {
                        range: [offset, if undo { 0 } else { len - cut }],
                        removed,
                        inserted,
                        identity: None,
                    }));
                }
                if self.start.saturating_add(self.removed) <= start {
                    range[0] = self.point(start, true);
                } else if self.start >= start.saturating_add(len) {
                    self.start = (self.start - len).saturating_add(target_len);
                } else {
                    return Err("Deleted native insertion anchor".into());
                }
            }
            Operation::SetAttributes {
                range,
                before,
                after,
                key,
            } => {
                if self.overlaps(*range) {
                    if self.removed != 0 {
                        return Err("Conflicting native attributes".into());
                    }
                    let cut = self.start - range[0];
                    let right = Operation::SetAttributes {
                        range: [self.start.saturating_add(self.inserted), range[1] - cut],
                        before: split_spans(before, self.start, self.inserted),
                        after: split_spans(after, self.start, self.inserted),
                        key: key.clone(),
                    };
                    range[1] = cut;
                    return Ok(Some(right));
                }
                self.range(range);
                for span in before.iter_mut().chain(after) {
                    self.range(&mut span.range);
                }
            }
            Operation::UpdateTable { _0: change } | Operation::ResizeAttachment { _0: change } => {
                if self.overlaps([change.offset, 1]) {
                    return Err("Deleted native object".into());
                }
                change.offset = self.point(change.offset, true);
            }
            Operation::Batch { _0: ops } => self.map_operations(ops, undo)?,
        }
        Ok(None)
    }
}

// If an event is discarded, its edits stay in the document. Older history
// must cross those edits as well as the peer splice.
fn local_maps(ops: &[Operation], undo: bool, maps: &mut Vec<NativeMap>) {
    for op in ops {
        match op {
            Operation::ReplaceText {
                range, inserted, ..
            } => {
                let old = range[1];
                let new = inserted.text.encode_utf16().count();
                maps.push(NativeMap {
                    start: range[0],
                    removed: if undo { old } else { new },
                    inserted: if undo { new } else { old },
                });
            }
            Operation::Batch { _0: nested } => local_maps(nested, undo, maps),
            _ => {}
        }
    }
}

#[derive(Serialize)]
struct ReplayPayload {
    before: Bookmark,
    after: Bookmark,
    operations: Vec<Operation>,
}

#[derive(Serialize)]
pub(super) struct Event {
    view: String,
    origin: String,
    intent: String,
    payload: ReplayPayload,
    bytes: usize,
    #[serde(skip)]
    group: Option<String>,
    #[serde(skip)]
    time: i64,
    #[serde(skip)]
    start: Option<usize>,
    #[serde(skip)]
    end: Option<usize>,
    #[serde(skip)]
    closed: bool,
}

impl Event {
    fn merges(
        &self,
        next: &NativeRecord,
        start: Option<usize>,
        removed: usize,
        inserted: usize,
    ) -> bool {
        if self.closed || self.view != next.view || self.group != next.group {
            return false;
        }
        if next.group.is_some() || matches!(next.policy, Policy::AppendToCurrent) {
            return true;
        }
        if !matches!(next.policy, Policy::Coalesce)
            || self.intent != next.intent
            || !(0..=next.interval).contains(&next.time.saturating_sub(self.time))
        {
            return false;
        }
        let Some(start) = start else {
            return false;
        };
        match next.intent.as_str() {
            "typing" | "composition" => removed == 0 && inserted > 0 && Some(start) == self.end,
            "deleteBackward" => {
                inserted == 0
                    && removed > 0
                    && self.start.is_some()
                    && start.checked_add(removed) == self.start
            }
            "deleteForward" => inserted == 0 && removed > 0 && Some(start) == self.start,
            _ => false,
        }
    }
}

impl EditorSession {
    pub fn record_native(&mut self, candidate: String, next: NativeRecord) -> Result<()> {
        self.validate_native_record(&candidate, &next)?;
        self.append_native_record(candidate, next);
        Ok(())
    }

    pub(super) fn validate_native_record(
        &self,
        candidate: &str,
        next: &NativeRecord,
    ) -> Result<()> {
        if !self.native_history
            || self.replay_pending()
            || candidate.is_empty()
            || self.history_ids.iter().any(|id| id == candidate)
            || self.redo_history_ids.iter().any(|id| id == candidate)
            || next.view.is_empty()
            || matches!(next.origin.as_str(), "remoteSync" | "undo" | "redo")
        {
            return Err("Invalid native history record".into());
        }
        Ok(())
    }

    // Only called for validated, distinct candidates. A merge always uses the
    // current top, including when a previous record in the same batch opened it.
    pub(super) fn append_native_record(&mut self, candidate: String, next: NativeRecord) -> String {
        let (start, removed, inserted) = match &next.operation {
            Operation::ReplaceText {
                range,
                removed,
                inserted,
                ..
            } => (
                Some(range[0]),
                removed.text.encode_utf16().count(),
                inserted.text.encode_utf16().count(),
            ),
            _ => (None, 0, 0),
        };
        let merge = self
            .history_ids
            .last()
            .filter(|id| {
                self.native_events
                    .get(*id)
                    .is_some_and(|e| e.merges(&next, start, removed, inserted))
            })
            .cloned();
        let id = merge.clone().unwrap_or(candidate);
        let closed = next.group.is_none()
            && (matches!(next.policy, Policy::Isolate)
                || !matches!(
                    next.intent.as_str(),
                    "typing" | "composition" | "deleteBackward" | "deleteForward"
                ));
        if merge.is_none() {
            self.close_native_group();
        }
        self.append_history_id(id.clone(), merge.is_some());
        let event = self
            .native_events
            .entry(id.clone())
            .or_insert_with(|| Event {
                view: next.view,
                origin: next.origin,
                intent: next.intent,
                payload: ReplayPayload {
                    before: next.before,
                    after: Bookmark::Document {},
                    operations: Vec::new(),
                },
                bytes: 256,
                group: next.group,
                time: next.time,
                start: None,
                end: None,
                closed,
            });
        event.payload.operations.push(next.operation);
        event.payload.after = next.after;
        event.time = next.time;
        event.start = start;
        event.end = start.and_then(|s| s.checked_add(inserted));
        event.bytes = event.bytes.saturating_add(next.bytes);
        event.closed = closed;
        id
    }

    pub fn close_native_group(&mut self) {
        if let Some(event) = self
            .history_ids
            .last()
            .and_then(|id| self.native_events.get_mut(id))
        {
            event.closed = true;
        }
    }

    pub fn native_event(&self, id: &str) -> Option<Value> {
        self.native_events
            .get(id)
            .map(|event| serde_json::json!(event))
    }

    pub fn native_snapshot(&self) -> Value {
        serde_json::json!(self.native_events)
    }

    pub fn remap_native(&mut self, maps: &[NativeMap]) -> Result<()> {
        if self.replay_pending()
            || maps
                .iter()
                .any(|m| m.start.checked_add(m.removed.max(m.inserted)).is_none())
        {
            return Err("Invalid native history mapping".into());
        }
        self.close_native_group();
        let mut dropped = Vec::new();
        for undo in [true, false] {
            let mut pending: Vec<_> = maps
                .iter()
                .copied()
                .filter(|m| m.removed != 0 || m.inserted != 0)
                .collect();
            let ids = if undo {
                &self.history_ids
            } else {
                &self.redo_history_ids
            };
            for index in 0..ids.len() {
                let id = &ids[if undo { ids.len() - index - 1 } else { index }];
                let Some(event) = self.native_events.get_mut(id) else {
                    continue;
                };
                let payload = &mut event.payload;
                let mut retained = Vec::new();
                local_maps(&payload.operations, undo, &mut retained);
                let mut projected = pending.clone();
                for map in &mut projected {
                    let (source, target) = if undo {
                        (&mut payload.after, &mut payload.before)
                    } else {
                        (&mut payload.before, &mut payload.after)
                    };
                    map.bookmark(source);
                    if map.map_operations(&mut payload.operations, undo).is_err() {
                        dropped.push(id.clone());
                        if !undo {
                            retained.reverse();
                        }
                        retained.append(&mut pending);
                        projected = retained;
                        break;
                    }
                    map.bookmark(target);
                }
                pending = projected;
            }
        }
        self.history_drop(&dropped);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn record(op: Value, intent: &str, group: Option<&str>) -> NativeRecord {
        serde_json::from_value(json!({
            "view":"host","origin":"userKeyboard","intent":intent,"group":group,
            "time":100, "interval":500,"policy":"coalesce","bytes":128,
            "before":{"text":{"anchor":{"offset":10,"blockID":"p"},"head":{"offset":5,"blockID":"q"},"affinity":"upstream"}},
            "after":{"tableCell":{"tableID":"t","row":1,"column":0,"textRange":[2,1]}},
            "operation":op,
        })).unwrap()
    }

    fn typing(start: usize) -> NativeRecord {
        record(
            json!({"replaceText":{"range":[start,0],"removed":{"text":"","runs":[]},
            "inserted":{"text":"😀","runs":[{"range":[0,2],"values":{"font":{"native":"token"}}}]}}}),
            "typing",
            None,
        )
    }

    fn splice(start: usize, old: &str, new: &str) -> Value {
        json!({"replaceText":{
            "range":[start,old.encode_utf16().count()],
            "removed":{"text":old,"runs":[]},
            "inserted":{"text":new,"runs":[]}
        }})
    }

    fn peer(start: usize) -> NativeMap {
        NativeMap {
            start,
            removed: 0,
            inserted: 1,
        }
    }

    // Exercise the same exact source match and evolving UTF-16 coordinates as
    // the native preflight, in both directions.
    fn replay(session: &mut EditorSession, id: &str, body: &str, undo: bool) -> String {
        fn apply(ops: &[Operation], body: &mut Vec<u16>, undo: bool) {
            for i in 0..ops.len() {
                match &ops[if undo { ops.len() - 1 - i } else { i }] {
                    Operation::ReplaceText {
                        range,
                        removed,
                        inserted,
                        ..
                    } => {
                        assert_eq!(range[1], removed.text.encode_utf16().count());
                        let (source, target) = if undo {
                            (inserted, removed)
                        } else {
                            (removed, inserted)
                        };
                        let expected = source.text.encode_utf16().collect::<Vec<_>>();
                        let slice = range[0]..range[0] + expected.len();
                        assert_eq!(body[slice.clone()], expected);
                        body.splice(slice, target.text.encode_utf16());
                    }
                    Operation::Batch { _0 } => apply(_0, body, undo),
                    Operation::SetAttributes { .. } => {}
                    _ => unreachable!(),
                }
            }
        }
        let mut body = body.encode_utf16().collect::<Vec<_>>();
        apply(
            &session.native_events[id].payload.operations,
            &mut body,
            undo,
        );
        if undo {
            session.history_undo(id).unwrap();
        } else {
            session.history_redo(id).unwrap();
        }
        String::from_utf16(&body).unwrap()
    }

    #[test]
    fn peer_insertions_split_nested_text_runs_and_mark_spans() {
        let mut session = EditorSession::new("doc", 1);
        session.use_native_history();
        let mut text = splice(1, "z", "ab😀cd");
        text["replaceText"]["inserted"]["runs"] = json!([
            {"range":[1,4],"values":{"font":{"native":"token"}}}
        ]);
        let op = json!({"batch":{"_0":[text,{"setAttributes":{
            "range":[1,6],"key":"bold","before":[{"range":[1,6]}],
            "after":[{"range":[1,6],"value":{"flag":{"_0":true}}}]
        }}]}});
        session
            .record_native("a".into(), record(op, "paste", None))
            .unwrap();
        session.remap_native(&[peer(3), peer(6)]).unwrap();
        let event = session.native_event("a").unwrap();
        // Both insertions project just past the restored "z", before offset 5.
        assert_eq!(event["payload"]["before"]["text"]["head"]["offset"], 7);
        let ops = &event["payload"]["operations"][0]["batch"]["_0"];
        for (index, (start, run)) in [(1, [1, 1]), (4, [0, 2]), (7, [0, 1])]
            .into_iter()
            .enumerate()
        {
            let fragment = &ops[index]["replaceText"]["inserted"];
            assert_eq!(fragment["runs"][0]["range"], json!(run));
            assert_eq!(fragment["runs"][0]["values"]["font"]["native"], "token");
            let mark = &ops[index + 3]["setAttributes"];
            for field in ["before", "after"] {
                assert_eq!(mark[field][0]["range"], json!([start, 2]));
            }
        }
        assert_eq!(replay(&mut session, "a", "<abX😀Ycd>", true), "<zXY>");
        assert_eq!(replay(&mut session, "a", "<zXY>", false), "<abX😀Ycd>");
        assert_eq!(session.undo_depth(), 0);
    }

    #[test]
    fn redo_deletion_preserves_a_peer_insertion_in_restored_text() {
        let mut session = EditorSession::new("doc", 1);
        session.use_native_history();
        session
            .record_native(
                "a".into(),
                record(splice(1, "ab", ""), "deleteBackward", None),
            )
            .unwrap();
        assert_eq!(replay(&mut session, "a", "<>", true), "<ab>");
        session.remap_native(&[peer(2)]).unwrap();
        assert_eq!(replay(&mut session, "a", "<aXb>", false), "<X>");
        assert_eq!(replay(&mut session, "a", "<X>", true), "<aXb>");
    }

    #[test]
    fn peer_coordinates_cross_coalesced_steps_and_both_stacks_in_replay_order() {
        let mut session = EditorSession::new("doc", 1);
        session.use_native_history();
        for (id, start, text) in [
            ("a", 1, "ab"),
            ("b", 0, "01"),
            ("c", 2, "23"),
            ("d", 0, "!"),
        ] {
            session
                .record_native(id.into(), record(splice(start, "", text), "typing", None))
                .unwrap();
        }
        assert_eq!(session.history_ids(), &["a", "b", "d"]);
        assert_eq!(replay(&mut session, "d", "!0123<ab>", true), "0123<ab>");
        session.remap_native(&[peer(2), peer(7)]).unwrap();
        assert_eq!(replay(&mut session, "b", "01X23<aYb>", true), "X<aYb>");
        assert_eq!(replay(&mut session, "a", "X<aYb>", true), "X<Y>");
        session.remap_native(&[peer(0)]).unwrap();
        assert_eq!(replay(&mut session, "a", "ZX<Y>", false), "ZX<aYb>");
        assert_eq!(replay(&mut session, "b", "ZX<aYb>", false), "Z01X23<aYb>");
        assert_eq!(
            replay(&mut session, "d", "Z01X23<aYb>", false),
            "Z!01X23<aYb>"
        );
    }

    #[test]
    fn discarded_group_keeps_its_surviving_offsets_for_older_undo() {
        let mut session = EditorSession::new("doc", 1);
        session.use_native_history();
        session
            .record_native("a".into(), record(splice(1, "", "ab"), "typing", None))
            .unwrap();
        session
            .record_native("b".into(), record(splice(0, "", "123"), "typing", None))
            .unwrap();
        session
            .remap_native(&[NativeMap {
                start: 1,
                removed: 1,
                inserted: 1,
            }])
            .unwrap();
        assert_eq!(session.history_ids(), &["a"]);
        assert_eq!(replay(&mut session, "a", "1X3<ab>", true), "1X3<>");
    }

    #[test]
    fn coalescing_respects_time_boundaries_and_excluded_origins() {
        let mut session = EditorSession::new("doc", 1);
        session.use_native_history();
        session.record_native("a".into(), typing(2)).unwrap();
        session.record_native("b".into(), typing(4)).unwrap();
        session.close_native_group();
        session.record_native("c".into(), typing(6)).unwrap();
        let mut later = typing(8);
        later.time = 601;
        session.record_native("d".into(), later).unwrap();
        for origin in ["remoteSync", "undo", "redo"] {
            let mut excluded = typing(10);
            excluded.origin = origin.into();
            assert!(session.record_native("e".into(), excluded).is_err());
        }
        assert_eq!(session.history_ids(), &["a", "c", "d"]);
        assert_eq!(session.undo_depth(), 0);
        session.history_clear();
        assert_eq!(session.native_snapshot(), json!({}));
    }

    #[test]
    fn native_maps_preserve_nested_operations_and_drop_only_conflicting_events() {
        let mut session = EditorSession::new("doc", 1);
        session.use_native_history();
        session.record_native("a".into(), typing(2)).unwrap();
        session
            .record_native(
                "b".into(),
                record(
                    json!({"batch":{"_0":[
                        {"updateTable":{"_0":{"offset":10,"occurrence":{"object":{"_0":"table"}}}}},
                        {"resizeAttachment":{"_0":{"offset":11,"updatedFraction":0.8}}},
                    ]}}),
                    "editTable",
                    Some("gesture"),
                ),
            )
            .unwrap();
        session
            .record_native(
                "c".into(),
                record(
                    json!({"setAttributes":{"range":[6,2],"key":"bold",
            "before":[{"range":[6,2]}],"after":[{"range":[6,2],"value":{"flag":{"_0":true}}}]}}),
                    "formatting",
                    Some("gesture"),
                ),
            )
            .unwrap();
        assert_eq!(session.history_ids(), &["a", "b"]);
        session.history_undo("b").unwrap();
        session
            .remap_native(&[
                NativeMap {
                    start: 0,
                    removed: 0,
                    inserted: 5,
                },
                NativeMap {
                    start: 1,
                    removed: 2,
                    inserted: 0,
                },
            ])
            .unwrap();
        let all = session.native_snapshot();
        let text = &all["a"]["payload"]["operations"][0]["replaceText"];
        assert_eq!(text["range"], json!([5, 0]));
        assert_eq!(
            text["inserted"]["runs"][0]["values"]["font"]["native"],
            "token"
        );
        let mixed = &all["b"]["payload"];
        assert_eq!(
            mixed["before"]["text"]["anchor"],
            json!({"offset":13,"blockID":"p"})
        );
        assert_eq!(
            mixed["before"]["text"]["head"],
            json!({"offset":8,"blockID":"q"})
        );
        assert_eq!(mixed["after"]["tableCell"]["textRange"], json!([2, 1]));
        let objects = &mixed["operations"][0]["batch"]["_0"];
        assert_eq!(objects[0]["updateTable"]["_0"]["offset"], 13);
        assert_eq!(objects[1]["resizeAttachment"]["_0"]["offset"], 14);
        assert_eq!(
            mixed["operations"][1]["setAttributes"]["after"][0]["range"],
            json!([9, 2])
        );
        session
            .remap_native(&[NativeMap {
                start: 6,
                removed: 0,
                inserted: 1,
            }])
            .unwrap();
        assert!(session.history_ids().is_empty());
        assert_eq!(session.redo_history_ids(), &["b"]);
        session
            .remap_native(&[NativeMap {
                start: 14,
                removed: 1,
                inserted: 0,
            }])
            .unwrap();
        assert!(session.redo_history_ids().is_empty());
        assert_eq!(session.native_snapshot(), json!({}));
    }
}
