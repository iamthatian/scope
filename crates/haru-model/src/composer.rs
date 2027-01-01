use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CreationOrigin {
    Inbox,
    Today,
    Upcoming,
    Project,
    BoardGroup,
    ListGroup,
    Calendar,
    TaskDetail,
    Subtask,
    Search,
    Graph,
    Focus,
    Review,
    QuickCapture,
    Completed,
    Trash,
    ArchivedProject,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PropertySource {
    Default,
    Inherited,
    NaturalLanguage,
    Explicit,
    ExplicitlyCleared,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DraftProperty<T> {
    pub value: Option<T>,
    pub source: PropertySource,
}

impl<T> DraftProperty<T> {
    pub fn empty() -> Self {
        Self {
            value: None,
            source: PropertySource::Default,
        }
    }

    pub fn inherited(value: T) -> Self {
        Self {
            value: Some(value),
            source: PropertySource::Inherited,
        }
    }

    pub fn explicit(value: T) -> Self {
        Self {
            value: Some(value),
            source: PropertySource::Explicit,
        }
    }

    pub fn cleared() -> Self {
        Self {
            value: None,
            source: PropertySource::ExplicitlyCleared,
        }
    }
}

/// Resolves property precedence according to the composer domain rules:
/// 1. Explicit user decision (including explicitly clearing a value)
/// 2. Accepted NLP interpretation
/// 3. Inherited context (group, slot, parent, navigation)
/// 4. Domain default
pub fn resolve_property_precedence<T: Clone>(
    explicit: Option<&DraftProperty<T>>,
    nlp: Option<&T>,
    inherited: Option<&T>,
    default: Option<&T>,
) -> DraftProperty<T> {
    if let Some(prop) = explicit {
        match prop.source {
            PropertySource::Explicit | PropertySource::ExplicitlyCleared => return prop.clone(),
            _ => {}
        }
    }
    if let Some(val) = nlp {
        return DraftProperty {
            value: Some(val.clone()),
            source: PropertySource::NaturalLanguage,
        };
    }
    if let Some(val) = inherited {
        return DraftProperty {
            value: Some(val.clone()),
            source: PropertySource::Inherited,
        };
    }
    DraftProperty {
        value: default.cloned(),
        source: PropertySource::Default,
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TaskCreationContext {
    pub origin: Option<CreationOrigin>,
    pub project_id: Option<String>,
    pub status_id: Option<String>,
    pub parent_id: Option<String>,
    pub task_date: Option<crate::task_date::TaskDate>,
    pub estimate: Option<i64>,
    pub priority: Option<u8>,
    #[serde(default)]
    pub label_ids: Vec<String>,
    pub section: Option<String>,
    pub milestone_id: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StageSnapshot {
    pub id: String,
    pub name: String,
    pub category: String,
    #[serde(default)]
    pub hidden: bool,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProjectSnapshot {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub retired: bool,
    #[serde(default)]
    pub removed: bool,
    #[serde(default)]
    pub stages: Vec<StageSnapshot>,
    #[serde(default)]
    pub milestone_ids: Vec<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ParentTaskSnapshot {
    pub id: String,
    pub project_id: Option<String>,
    #[serde(default)]
    pub trashed: bool,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogSnapshot {
    #[serde(default)]
    pub projects: Vec<ProjectSnapshot>,
    #[serde(default)]
    pub tag_ids: Vec<String>,
    #[serde(default)]
    pub parents: Vec<ParentTaskSnapshot>,
}

impl CatalogSnapshot {
    fn active_project(&self, id: &str) -> Option<&ProjectSnapshot> {
        self.projects
            .iter()
            .find(|p| p.id == id && !p.removed && !p.retired)
    }

    fn stages_for(&self, project_id: Option<&str>) -> Vec<StageSnapshot> {
        if let Some(pid) = project_id {
            if let Some(project) = self.active_project(pid) {
                if !project.stages.is_empty() {
                    return project.stages.clone();
                }
            }
        }
        standard_stages()
    }

    fn default_initial_status(&self, project_id: Option<&str>) -> String {
        let stages = self.stages_for(project_id);
        stages
            .iter()
            .find(|s| s.category == "ready")
            .or_else(|| {
                stages
                    .iter()
                    .find(|s| s.category != "done" && s.category != "canceled")
            })
            .map(|s| s.id.clone())
            .unwrap_or_else(|| "ready".to_string())
    }

    fn is_valid_open_status(&self, project_id: Option<&str>, status_id: &str) -> bool {
        let stages = self.stages_for(project_id);
        stages
            .iter()
            .any(|s| s.id == status_id && s.category != "done" && s.category != "canceled")
    }

    fn stage_name(&self, project_id: Option<&str>, status_id: &str) -> Option<String> {
        let stages = self.stages_for(project_id);
        stages
            .iter()
            .find(|s| s.id == status_id)
            .map(|s| s.name.clone())
    }
}

pub fn standard_stages() -> Vec<StageSnapshot> {
    vec![
        StageSnapshot {
            id: "backlog".into(),
            name: "Backlog".into(),
            category: "backlog".into(),
            hidden: false,
        },
        StageSnapshot {
            id: "ready".into(),
            name: "Todo".into(),
            category: "ready".into(),
            hidden: false,
        },
        StageSnapshot {
            id: "prepared".into(),
            name: "Ready".into(),
            category: "ready".into(),
            hidden: false,
        },
        StageSnapshot {
            id: "started".into(),
            name: "In Progress".into(),
            category: "started".into(),
            hidden: false,
        },
        StageSnapshot {
            id: "review".into(),
            name: "In Review".into(),
            category: "started".into(),
            hidden: false,
        },
        StageSnapshot {
            id: "done".into(),
            name: "Done".into(),
            category: "done".into(),
            hidden: false,
        },
        StageSnapshot {
            id: "canceled".into(),
            name: "Canceled".into(),
            category: "canceled".into(),
            hidden: false,
        },
        StageSnapshot {
            id: "duplicate".into(),
            name: "Duplicate".into(),
            category: "canceled".into(),
            hidden: false,
        },
    ]
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ResolvedCreationContext {
    pub origin: CreationOrigin,
    pub project_id: Option<String>,
    /// Only populated when a non-default open status was explicitly inherited (e.g., In Progress or Backlog).
    pub status_id: Option<String>,
    /// The canonical default status for the resolved destination (for reference / comparison).
    pub default_status_id: String,
    pub parent_id: Option<String>,
    pub task_date: Option<crate::task_date::TaskDate>,
    pub estimate: Option<i64>,
    pub priority: Option<u8>,
    pub label_ids: Vec<String>,
    pub section: Option<String>,
    pub milestone_id: Option<String>,
}

/// Resolves semantic creation context into validated inherited defaults.
/// Never creates completed/canceled tasks
/// from completed groups, and falls back to Inbox for archived/deleted/search/trash contexts.
pub fn resolve_context(
    context: &TaskCreationContext,
    catalog: &CatalogSnapshot,
    now: f64,
) -> ResolvedCreationContext {
    let origin = context.origin.unwrap_or(CreationOrigin::Inbox);
    let valid_tags: HashSet<&str> = catalog.tag_ids.iter().map(String::as_str).collect();

    // 1. Resolve destination project
    let resolved_project_id: Option<String> = match origin {
        CreationOrigin::Inbox
        | CreationOrigin::Today
        | CreationOrigin::Upcoming
        | CreationOrigin::Search
        | CreationOrigin::Trash
        | CreationOrigin::ArchivedProject
        | CreationOrigin::QuickCapture => None,
        CreationOrigin::Subtask => {
            // Subtask inherits parent's project if parent exists and is not trashed
            let parent_project = context.parent_id.as_deref().and_then(|pid| {
                catalog
                    .parents
                    .iter()
                    .find(|p| p.id == pid && !p.trashed)
                    .and_then(|p| p.project_id.as_deref())
            });
            parent_project
                .or(context.project_id.as_deref())
                .and_then(|id| catalog.active_project(id).map(|p| p.id.clone()))
        }
        CreationOrigin::Project
        | CreationOrigin::BoardGroup
        | CreationOrigin::ListGroup
        | CreationOrigin::Calendar
        | CreationOrigin::TaskDetail
        | CreationOrigin::Graph
        | CreationOrigin::Focus
        | CreationOrigin::Review
        | CreationOrigin::Completed => context
            .project_id
            .as_deref()
            .and_then(|id| catalog.active_project(id).map(|p| p.id.clone())),
    };

    let default_status_id = catalog.default_initial_status(resolved_project_id.as_deref());

    // 2. Resolve inherited status (only from explicit group/column contexts, and never terminal)
    let resolved_status_id = match origin {
        CreationOrigin::BoardGroup | CreationOrigin::ListGroup => context
            .status_id
            .as_deref()
            .filter(|s| catalog.is_valid_open_status(resolved_project_id.as_deref(), s))
            .filter(|s| *s != default_status_id)
            .map(str::to_owned),
        _ => None,
    };

    // 3. Resolve parent (only for explicit Subtask origin, and parent must match destination)
    let resolved_parent_id = if origin == CreationOrigin::Subtask {
        context.parent_id.as_deref().and_then(|pid| {
            catalog
                .parents
                .iter()
                .find(|p| {
                    p.id == pid
                        && !p.trashed
                        && p.project_id.as_deref() == resolved_project_id.as_deref()
                })
                .map(|p| p.id.clone())
        })
    } else {
        None
    };

    // Native callers supply the selected civil day in the user's time zone.
    let task_date = context.task_date.or_else(|| {
        if origin != CreationOrigin::Today {
            return None;
        }
        let zone = chrono_tz::UTC;
        let day = crate::recurrence::local(now, zone).ok()?.date();
        let start = crate::recurrence::resolve(zone, day.into()).ok()?;
        crate::task_date::TaskDate::new(start, None, false, zone).ok()
    });

    // 5. Resolve explicit group priority / labels / section / milestone
    let resolved_priority = match origin {
        CreationOrigin::BoardGroup | CreationOrigin::ListGroup => {
            context.priority.filter(|&p| (1..=3).contains(&p))
        }
        _ => None,
    };

    let resolved_labels: Vec<String> = match origin {
        CreationOrigin::BoardGroup | CreationOrigin::ListGroup => context
            .label_ids
            .iter()
            .filter(|id| valid_tags.contains(id.as_str()))
            .cloned()
            .collect(),
        _ => Vec::new(),
    };

    let resolved_section = match origin {
        CreationOrigin::BoardGroup | CreationOrigin::ListGroup => context
            .section
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned),
        _ => None,
    };

    let resolved_milestone = match origin {
        CreationOrigin::BoardGroup | CreationOrigin::ListGroup => {
            context.milestone_id.as_deref().and_then(|mid| {
                resolved_project_id
                    .as_deref()
                    .and_then(|pid| catalog.active_project(pid))
                    .filter(|p| p.milestone_ids.iter().any(|m| m == mid))
                    .map(|_| mid.to_owned())
            })
        }
        _ => None,
    };

    ResolvedCreationContext {
        origin,
        project_id: resolved_project_id,
        status_id: resolved_status_id,
        default_status_id,
        parent_id: resolved_parent_id,
        task_date,
        estimate: context.estimate.filter(|n| *n > 0),
        priority: resolved_priority,
        label_ids: resolved_labels,
        section: resolved_section,
        milestone_id: resolved_milestone,
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TaskDraftInput {
    pub title: String,
    pub project_id: Option<String>,
    pub status_id: Option<String>,
    pub parent_id: Option<String>,
    pub milestone_id: Option<String>,
    #[serde(default)]
    pub label_ids: Vec<String>,
    pub priority: Option<u8>,
    pub task_date: Option<crate::task_date::TaskDate>,
    pub estimate: Option<i64>,
    pub recurrence: Option<Value>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DestinationRevalidation {
    pub project_id: Option<String>,
    pub status_id: Option<String>,
    pub status_reset_to_name: Option<String>,
    pub parent_id: Option<String>,
    pub parent_cleared: bool,
    pub milestone_id: Option<String>,
    pub milestone_cleared: bool,
    pub label_ids: Vec<String>,
    pub notice: Option<String>,
}

/// Revalidates project-dependent properties when the user switches destination project.
/// Retains date, estimate, priority, description, and workspace-compatible labels.
pub fn revalidate_destination(
    draft: &TaskDraftInput,
    new_project_id: Option<&str>,
    catalog: &CatalogSnapshot,
) -> DestinationRevalidation {
    let target_project = new_project_id
        .filter(|id| !id.is_empty())
        .and_then(|id| catalog.active_project(id).map(|p| p.id.clone()));

    let default_status = catalog.default_initial_status(target_project.as_deref());
    let mut notices = Vec::new();

    // 1. Status: retain if compatible with destination's open stages; otherwise use default and report change
    let (status_id, status_reset_to_name) = if let Some(ref current) = draft.status_id {
        if catalog.is_valid_open_status(target_project.as_deref(), current) {
            if *current == default_status {
                (None, None)
            } else {
                (Some(current.clone()), None)
            }
        } else {
            let name = catalog
                .stage_name(target_project.as_deref(), &default_status)
                .unwrap_or_else(|| "Todo".to_string());
            notices.push(format!("Status reset to {name}"));
            (None, Some(name))
        }
    } else {
        (None, None)
    };

    // 2. Parent task: require compatible project relationship
    let (parent_id, parent_cleared) = if let Some(ref pid) = draft.parent_id {
        let compatible = catalog.parents.iter().any(|p| {
            p.id == *pid && !p.trashed && p.project_id.as_deref() == target_project.as_deref()
        });
        if compatible {
            (Some(pid.clone()), false)
        } else {
            notices.push("Parent task cleared".to_string());
            (None, true)
        }
    } else {
        (None, false)
    };

    // 3. Milestone: must belong to destination project
    let (milestone_id, milestone_cleared) = if let Some(ref mid) = draft.milestone_id {
        let compatible = target_project
            .as_deref()
            .and_then(|pid| catalog.active_project(pid))
            .is_some_and(|p| p.milestone_ids.iter().any(|m| m == mid));
        if compatible {
            (Some(mid.clone()), false)
        } else {
            (None, true)
        }
    } else {
        (None, false)
    };

    // 4. Labels: retain workspace-compatible labels
    let valid_tags: HashSet<&str> = catalog.tag_ids.iter().map(String::as_str).collect();
    let label_ids: Vec<String> = draft
        .label_ids
        .iter()
        .filter(|id| valid_tags.contains(id.as_str()))
        .cloned()
        .collect();

    DestinationRevalidation {
        project_id: target_project,
        status_id,
        status_reset_to_name,
        parent_id,
        parent_cleared,
        milestone_id,
        milestone_cleared,
        label_ids,
        notice: if notices.is_empty() {
            None
        } else {
            Some(notices.join(" · "))
        },
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DraftValidationResult {
    pub valid: bool,
    pub errors: Vec<String>,
}

/// Validates a draft before persistence.
pub fn validate_draft(draft: &TaskDraftInput, catalog: &CatalogSnapshot) -> DraftValidationResult {
    let mut errors = Vec::new();

    if draft.task_date.is_some_and(|d| d.check().is_err()) {
        errors.push("Invalid task date.".to_string());
    }
    if draft.title.trim().is_empty() {
        errors.push("Enter a task title.".to_string());
    }

    if let Some(ref pid) = draft.project_id {
        if !pid.is_empty() {
            let project = catalog.projects.iter().find(|p| p.id == *pid);
            match project {
                None => errors.push(
                    "Selected project no longer exists. Choose another destination.".to_string(),
                ),
                Some(p) if p.removed => errors
                    .push("Selected project was deleted. Choose another destination.".to_string()),
                Some(p) if p.retired => {
                    errors.push("Cannot create tasks in an archived project.".to_string())
                }
                Some(_) => {}
            }
        }
    }

    if let Some(ref sid) = draft.status_id {
        if !sid.is_empty() && !catalog.is_valid_open_status(draft.project_id.as_deref(), sid) {
            errors.push("Selected status is no longer valid for this destination.".to_string());
        }
    }

    if let Some(ref parent_id) = draft.parent_id {
        if !parent_id.is_empty() {
            let parent = catalog
                .parents
                .iter()
                .find(|p| p.id == *parent_id && !p.trashed);
            match parent {
                None => errors.push("Parent task is no longer available.".to_string()),
                Some(p) if p.project_id.as_deref() != draft.project_id.as_deref() => {
                    errors.push("Parent task belongs to a different project.".to_string());
                }
                Some(_) => {}
            }
        }
    }

    if let Some(p) = draft.priority {
        if !(1..=3).contains(&p) {
            errors.push("Priority must be Low, Medium, or High.".to_string());
        }
    }

    if let Some(ref rec) = draft.recurrence {
        if rec.is_object() {
            let days = rec["days"].as_i64().unwrap_or(1);
            let unit = rec["unit"].as_str().unwrap_or("");
            if unit == "weekdays" && days == 0 {
                errors.push("Select at least one weekday for recurrence.".to_string());
            }
            if let (Some(anchor), Some(until)) = (rec["anchor"].as_f64(), rec["until"].as_f64()) {
                if until <= anchor {
                    errors.push(
                        "Recurrence end date must be after the first occurrence.".to_string(),
                    );
                }
            }
        }
    }

    // Check duplicate project lookup map isn't needed; return result
    let _ = HashMap::<String, String>::new();

    DraftValidationResult {
        valid: errors.is_empty(),
        errors,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn sample_catalog() -> CatalogSnapshot {
        CatalogSnapshot {
            projects: vec![
                ProjectSnapshot {
                    id: "proj-haru".into(),
                    name: "Haru".into(),
                    retired: false,
                    removed: false,
                    stages: vec![
                        StageSnapshot {
                            id: "backlog".into(),
                            name: "Backlog".into(),
                            category: "backlog".into(),
                            hidden: false,
                        },
                        StageSnapshot {
                            id: "ready".into(),
                            name: "Todo".into(),
                            category: "ready".into(),
                            hidden: false,
                        },
                        StageSnapshot {
                            id: "started".into(),
                            name: "In Progress".into(),
                            category: "started".into(),
                            hidden: false,
                        },
                        StageSnapshot {
                            id: "proofreading".into(),
                            name: "Proofreading".into(),
                            category: "started".into(),
                            hidden: false,
                        },
                        StageSnapshot {
                            id: "done".into(),
                            name: "Done".into(),
                            category: "done".into(),
                            hidden: false,
                        },
                    ],
                    milestone_ids: vec!["ms-1".into()],
                },
                ProjectSnapshot {
                    id: "proj-doodle".into(),
                    name: "Doodle".into(),
                    retired: false,
                    removed: false,
                    stages: standard_stages(),
                    milestone_ids: vec![],
                },
                ProjectSnapshot {
                    id: "proj-archived".into(),
                    name: "Old".into(),
                    retired: true,
                    removed: false,
                    stages: standard_stages(),
                    milestone_ids: vec![],
                },
            ],
            tag_ids: vec!["tag-eng".into(), "tag-design".into()],
            parents: vec![
                ParentTaskSnapshot {
                    id: "task-1".into(),
                    project_id: Some("proj-haru".into()),
                    trashed: false,
                },
                ParentTaskSnapshot {
                    id: "task-trashed".into(),
                    project_id: Some("proj-haru".into()),
                    trashed: true,
                },
            ],
        }
    }

    #[test]
    fn context_resolution_table() {
        let catalog = sample_catalog();
        let now = 799_977_600.0;
        let day = |at| crate::task_date::TaskDate::new(at, None, false, chrono_tz::UTC).unwrap();

        // Inbox -> Inbox, no properties
        let r = resolve_context(
            &TaskCreationContext {
                origin: Some(CreationOrigin::Inbox),
                ..Default::default()
            },
            &catalog,
            now,
        );
        assert_eq!(r.project_id, None);
        assert_eq!(r.status_id, None);
        assert_eq!(r.task_date, None);

        // Today -> Inbox, scheduled today
        let r = resolve_context(
            &TaskCreationContext {
                origin: Some(CreationOrigin::Today),
                ..Default::default()
            },
            &catalog,
            now,
        );
        assert_eq!(r.project_id, None);
        assert_eq!(r.task_date, Some(day(now)));
        assert!(!r.task_date.unwrap().timed());

        // Upcoming with focused date group -> Inbox + group date
        let r = resolve_context(
            &TaskCreationContext {
                origin: Some(CreationOrigin::Upcoming),
                task_date: Some(day(now + 86400.0)),
                ..Default::default()
            },
            &catalog,
            now,
        );
        assert_eq!(r.project_id, None);
        assert_eq!(r.task_date, Some(day(now + 86400.0)));

        // Project -> Current project, default status (not shown as non-default)
        let r = resolve_context(
            &TaskCreationContext {
                origin: Some(CreationOrigin::Project),
                project_id: Some("proj-haru".into()),
                ..Default::default()
            },
            &catalog,
            now,
        );
        assert_eq!(r.project_id.as_deref(), Some("proj-haru"));
        assert_eq!(r.status_id, None);
        assert_eq!(r.default_status_id, "ready");

        // Board focused column (In Progress) -> project + non-default status
        let r = resolve_context(
            &TaskCreationContext {
                origin: Some(CreationOrigin::BoardGroup),
                project_id: Some("proj-haru".into()),
                status_id: Some("started".into()),
                task_date: Some(day(now)),
                ..Default::default()
            },
            &catalog,
            now,
        );
        assert_eq!(r.project_id.as_deref(), Some("proj-haru"));
        assert_eq!(r.status_id.as_deref(), Some("started"));
        assert_eq!(r.task_date, Some(day(now)));

        // Board focused column (Done) -> never silently creates completed task
        let r = resolve_context(
            &TaskCreationContext {
                origin: Some(CreationOrigin::BoardGroup),
                project_id: Some("proj-haru".into()),
                status_id: Some("done".into()),
                ..Default::default()
            },
            &catalog,
            now,
        );
        assert_eq!(r.status_id, None);

        // Combined context: Project + Calendar time slot
        let r = resolve_context(
            &TaskCreationContext {
                origin: Some(CreationOrigin::Calendar),
                project_id: Some("proj-haru".into()),
                task_date: Some(
                    crate::task_date::TaskDate::new(
                        now + 3600.,
                        Some(now + 6300.),
                        true,
                        chrono_tz::UTC,
                    )
                    .unwrap(),
                ),
                estimate: Some(120),
                ..Default::default()
            },
            &catalog,
            now,
        );
        assert_eq!(r.project_id.as_deref(), Some("proj-haru"));
        assert_eq!(r.task_date.unwrap().minutes(), Some(45));
        assert_eq!(r.estimate, Some(120));

        // Subtask -> inherits parent's project + parent_id
        let r = resolve_context(
            &TaskCreationContext {
                origin: Some(CreationOrigin::Subtask),
                parent_id: Some("task-1".into()),
                ..Default::default()
            },
            &catalog,
            now,
        );
        assert_eq!(r.project_id.as_deref(), Some("proj-haru"));
        assert_eq!(r.parent_id.as_deref(), Some("task-1"));

        // Archived project / Search / Trash / QuickCapture -> Inbox, no properties
        for origin in [
            CreationOrigin::ArchivedProject,
            CreationOrigin::Search,
            CreationOrigin::Trash,
            CreationOrigin::QuickCapture,
        ] {
            let r = resolve_context(
                &TaskCreationContext {
                    origin: Some(origin),
                    project_id: Some("proj-archived".into()),
                    status_id: Some("started".into()),
                    ..Default::default()
                },
                &catalog,
                now,
            );
            assert_eq!(r.project_id, None, "origin={origin:?}");
            assert_eq!(r.status_id, None, "origin={origin:?}");
        }
    }

    #[test]
    fn property_provenance_precedence() {
        // Explicit clearing beats NLP and Inherited
        let cleared: DraftProperty<String> = DraftProperty::cleared();
        let nlp = "tomorrow".to_string();
        let inherited = "today".to_string();
        let resolved =
            resolve_property_precedence(Some(&cleared), Some(&nlp), Some(&inherited), None);
        assert_eq!(resolved.value, None);
        assert_eq!(resolved.source, PropertySource::ExplicitlyCleared);

        // Explicit value beats NLP
        let explicit = DraftProperty::explicit("friday".to_string());
        let resolved =
            resolve_property_precedence(Some(&explicit), Some(&nlp), Some(&inherited), None);
        assert_eq!(resolved.value.as_deref(), Some("friday"));
        assert_eq!(resolved.source, PropertySource::Explicit);

        // NLP beats Inherited
        let resolved = resolve_property_precedence(None, Some(&nlp), Some(&inherited), None);
        assert_eq!(resolved.value.as_deref(), Some("tomorrow"));
        assert_eq!(resolved.source, PropertySource::NaturalLanguage);

        // Inherited beats Default
        let default = "inbox".to_string();
        let resolved = resolve_property_precedence(None, None, Some(&inherited), Some(&default));
        assert_eq!(resolved.value.as_deref(), Some("today"));
        assert_eq!(resolved.source, PropertySource::Inherited);
    }

    #[test]
    fn destination_revalidation_resets_incompatible_status_and_parent() {
        let catalog = sample_catalog();
        let draft = TaskDraftInput {
            title: "Ship sync".into(),
            project_id: Some("proj-haru".into()),
            status_id: Some("proofreading".into()), // custom stage only in Haru
            parent_id: Some("task-1".into()),
            milestone_id: Some("ms-1".into()),
            label_ids: vec!["tag-eng".into(), "tag-deleted".into()],
            priority: Some(3),
            task_date: Some(
                crate::task_date::TaskDate::new(
                    800_000_000.,
                    Some(800_100_000.),
                    true,
                    chrono_tz::UTC,
                )
                .unwrap(),
            ),
            estimate: Some(30),
            recurrence: None,
        };

        let reval = revalidate_destination(&draft, Some("proj-doodle"), &catalog);
        assert_eq!(reval.project_id.as_deref(), Some("proj-doodle"));
        assert_eq!(reval.status_id, None);
        assert_eq!(reval.status_reset_to_name.as_deref(), Some("Todo"));
        assert_eq!(reval.parent_id, None);
        assert!(reval.parent_cleared);
        assert_eq!(reval.milestone_id, None);
        assert!(reval.milestone_cleared);
        assert_eq!(reval.label_ids, vec!["tag-eng".to_string()]);
        assert!(reval.notice.is_some());
    }

    #[test]
    fn validation_catches_invalid_title_archived_project_and_bad_recurrence() {
        let catalog = sample_catalog();
        let bad = TaskDraftInput {
            title: "   ".into(),
            project_id: Some("proj-archived".into()),
            status_id: Some("done".into()),
            recurrence: Some(json!({"unit": "weekdays", "days": 0})),
            ..Default::default()
        };
        let res = validate_draft(&bad, &catalog);
        assert!(!res.valid);
        assert_eq!(res.errors.len(), 4);
    }
}
