//! A disposable, per-open-store projection. Never trust a caller's generation
//! after another process has written, or retain document bodies in this cache.
use crate::Store;
use haru_model::{field, organization, tasks, Domain, Result};
use serde_json::{json, Value};
use std::collections::HashMap;

#[derive(Default)]
pub(crate) struct Cache {
    generation: i64,
    positions: HashMap<String, usize>,
    rows: Vec<Value>,
}
impl Cache {
    fn update(&mut self, mut row: Value) -> Result<()> {
        let index = *self
            .positions
            .entry(field(&row, "id")?.to_owned())
            .or_insert(self.rows.len());
        if let Some(map) = row.as_object_mut() {
            map.retain(|k, _| {
                matches!(
                    k.as_str(),
                    "id" | "habitOwner"
                        | "taskDate"
                        | "estimate"
                        | "recurrence"
                        | "planned"
                        | "start"
                        | "date"
                        | "completed"
                        | "pinned"
                        | "trashed"
                        | "deletedAt"
                        | "collectionID"
                        | "parentID"
                        | "reminder"
                        | "alertMinutes"
                        | "snoozedUntil"
                        | "canceled"
                        | "placeAlert"
                        | "dependencies"
                        | "waiting"
                        | "someday"
                        | "subscribed"
                        | "todayRank"
                        | "listRank"
                        | "position"
                        | "status"
                        | "milestoneID"
                        | "tagIDs"
                        | "priority"
                        | "duration"
                        | "effort"
                        | "modified"
                )
            });
        }
        if index == self.rows.len() {
            self.rows.push(row)
        } else {
            self.rows[index] = row
        }
        Ok(())
    }
}
impl Store {
    pub fn local_schedule(&mut self, generation: i64, request: &Value) -> Result<Value> {
        if self.domain() != Domain::Tasks {
            return Err("Tasks only".into());
        }
        if self.version()? != generation {
            return Ok(json!({}));
        }
        let mut cache = self.task_cache.take().unwrap_or_default();
        if cache.generation != generation || cache.rows.is_empty() {
            let changes = if cache.rows.is_empty() {
                None
            } else {
                self.changed_items(cache.generation, generation)?
            };
            let rows = if let Some(delta) = changes {
                delta
            } else {
                cache = Cache::default();
                let rows = self.rows()?;
                if self.version()? != generation {
                    return Ok(json!({}));
                }
                organization::catalog(Domain::Tasks, rows).0
            };
            for row in rows {
                cache.update(row)?;
            }
            cache.generation = generation;
        }
        let plan = tasks::plan_rows(request, &cache.rows, true)?;
        self.task_cache = Some(cache);
        Ok(json!({"rows":[plan]}))
    }
}
