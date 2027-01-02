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
    runs: Vec<Value>,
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

#[derive(Deserialize)]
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

    /// An overlapping event is discarded as a unit, including any earlier
    /// operations already mapped within its batch.
    fn map_operation(&self, op: &mut Operation) -> bool {
        match op {
            Operation::ReplaceText {
                range, inserted, ..
            } => {
                if self.overlaps(*range)
                    || self.overlaps([range[0], inserted.text.encode_utf16().count()])
                {
                    return false;
                }
                range[0] = self.point(range[0], true);
            }
            Operation::SetAttributes {
                range,
                before,
                after,
                ..
            } => {
                if self.overlaps(*range) {
                    return false;
                }
                self.range(range);
                for span in before.iter_mut().chain(after) {
                    self.range(&mut span.range);
                }
            }
            Operation::UpdateTable { _0: change } | Operation::ResizeAttachment { _0: change } => {
                if self.overlaps([change.offset, 1]) {
                    return false;
                }
                change.offset = self.point(change.offset, true);
            }
            Operation::Batch { _0: ops } => return ops.iter_mut().all(|op| self.map_operation(op)),
        }
        true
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
        if !self.native_history
            || self.replay_pending()
            || candidate.is_empty()
            || self.history_ids.contains(&candidate)
            || self.redo_history_ids.contains(&candidate)
            || next.view.is_empty()
            || matches!(next.origin.as_str(), "remoteSync" | "undo" | "redo")
        {
            return Err("Invalid native history record".into());
        }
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
        self.history_record(id.clone(), merge.is_some())?;
        let event = self.native_events.entry(id).or_insert_with(|| Event {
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
        Ok(())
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
        for (id, event) in &mut self.native_events {
            let payload = &mut event.payload;
            for map in maps {
                if !payload
                    .operations
                    .iter_mut()
                    .all(|op| map.map_operation(op))
                {
                    dropped.push(id.clone());
                    break;
                }
                map.bookmark(&mut payload.before);
                map.bookmark(&mut payload.after);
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
