//! Additional Foundation decoding constraints for untrusted external writes.
//! These projections validate borrowed JSON without rewriting unknown fields.
//! Domain rules still live in haru-model and apply to every writer.
use haru_model::{Domain, Result};
use serde::Deserialize;
use serde_json::Value;

#[allow(dead_code)]
mod shape {
    use serde::Deserialize;
    use uuid::Uuid;

    #[derive(Deserialize)]
    pub(super) struct Common {
        filter: Option<Filter>,
        planning: Option<Planning>,
        recurrence: Option<Recurrence>,
    }
    #[derive(Deserialize)]
    struct Rule {
        id: Uuid,
        field: String,
        op: String,
        value: String,
        exclude: bool,
        children: Option<Vec<Rule>>,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Filter {
        text: String,
        tag: Option<String>,
        collection: Option<String>,
        sort: Option<String>,
        grouping: Option<String>,
        layout: Option<String>,
        start: Option<f64>,
        end: Option<f64>,
        title_only: bool,
        files_only: bool,
        starred: bool,
        descendants: Option<bool>,
        favorite: Option<bool>,
        rule: Option<Rule>,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Planning {
        summary: String,
        status: String,
        health: String,
        labels: String,
        note: String,
        start: Option<f64>,
        target: Option<f64>,
        start_focus: bool,
        ready_on_unblock: bool,
        priority: i64,
        archive_days: i64,
        requires: Vec<String>,
        #[serde(default)]
        workflow_enabled: Option<bool>,
        #[serde(default)]
        workflow_scheme: Option<String>,
        #[serde(default)]
        stages: Vec<Stage>,
        milestones: Vec<Milestone>,
    }
    #[derive(Deserialize)]
    struct Stage {
        id: String,
        name: String,
        category: String,
        color: String,
        hidden: bool,
    }
    #[derive(Deserialize)]
    struct Milestone {
        id: String,
        name: String,
        target: Option<f64>,
    }
    #[derive(Deserialize)]
    struct Recurrence {
        zone: String,
        unit: String,
        anchor: f64,
        cursor: f64,
        until: Option<f64>,
        after: bool,
        reset: bool,
        days: i64,
        interval: i64,
        index: i64,
        limit: Option<i64>,
    }
    #[derive(Deserialize)]
    pub(super) struct Note {
        properties: Option<Vec<Property>>,
    }
    #[derive(Deserialize)]
    struct Property {
        id: Uuid,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    pub(super) struct Task {
        #[serde(rename = "milestoneID")]
        milestone_id: Option<String>,
        duplicate_of: Option<String>,
        completed: Option<f64>,
        reminder: Option<f64>,
        snoozed_until: Option<f64>,
        canceled: Option<f64>,
        auto_finish: Option<bool>,
        today_rank: Option<i64>,
        place_alert: Option<PlaceAlert>,
        activity: Option<Vec<Activity>>,
    }
    #[derive(Deserialize)]
    struct PlaceAlert {
        leaving: bool,
        radius: i64,
    }
    #[derive(Deserialize)]
    struct Activity {
        key: String,
        from: String,
        to: String,
        at: f64,
    }
}

fn validate<'a, T: Deserialize<'a>>(v: &'a Value) -> Result<()> {
    serde_path_to_error::deserialize::<_, T>(v).map_err(haru_model::Error::import)?;
    Ok(())
}

pub fn check(domain: Domain, v: &Value) -> Result<()> {
    if !v["planning"].is_null() && v["kind"] != "project" {
        return Err("Expected project".into());
    }
    validate::<shape::Common>(v)?;
    if v.get("kind").is_some() {
        return Ok(());
    }
    match domain {
        Domain::Notes => validate::<shape::Note>(v),
        Domain::Tasks => validate::<shape::Task>(v),
        Domain::Journal => Ok(()),
    }
}

#[test]
fn nested_paths_and_forward_compatibility() {
    use serde_json::json;
    assert!(check(Domain::Tasks, &json!({"milestoneID":null,"future":{}})).is_ok());
    let error = check(
        Domain::Tasks,
        &json!({"activity":[{"key":"k","from":"a","to":"b","at":"yesterday"}]}),
    )
    .unwrap_err();
    assert!(error.to_string().contains("activity[0].at"));
    assert!(check(Domain::Notes, &json!({"properties":[{"id":"bad"}]})).is_err());
    assert!(check(Domain::Tasks, &json!({"todayRank":0.5})).is_err());
}
