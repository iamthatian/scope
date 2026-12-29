//! Shared graph query vocabulary and local, disposable drawing geometry.
use serde::{Deserialize, Serialize};
pub const MAX_DEPTH: u8 = 12;

macro_rules! choices {
    ($name:ident { $($variant:ident),* }) => {
        #[derive(Debug,Clone,Copy,PartialEq,Eq,PartialOrd,Ord,Serialize,Deserialize)]
        #[cfg_attr(feature="schema",derive(schemars::JsonSchema))]
        #[serde(rename_all="camelCase")]
        pub enum $name { $($variant),* }
    };
}
choices!(Projection {
    Dependencies,
    Backlinks,
    All
});
choices!(Direction {
    Incoming,
    Outgoing,
    Both
});
choices!(Relation {
    Blocks,
    References,
    Related,
    DerivedFrom,
    ParentOf,
    DuplicateOf
});
choices!(Flow {
    Horizontal,
    Vertical,
    Spatial
});
choices!(NodeState {
    Ready,
    Blocked,
    Completed,
    Canceled,
    Someday,
    InProgress,
    Linked,
    Unavailable,
    Project
});

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Node {
    pub key: String,
    pub domain: super::Domain,
    pub id: String,
    pub title: String,
    pub state: NodeState,
    pub revision: Option<i64>,
    pub x: f64,
    pub y: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Edge {
    pub source: String,
    pub target: String,
    pub kind: Relation,
    pub context: Option<String>,
    pub points: Vec<[f64; 2]>,
    pub blocking: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Snapshot {
    pub nodes: Vec<Node>,
    pub edges: Vec<Edge>,
    pub conflicts: Vec<Edge>,
    pub order: Vec<String>,
    pub ready: Vec<String>,
    pub critical_path: Vec<String>,
    pub critical_minutes: Option<u64>,
    pub width: f64,
    pub height: f64,
    pub card_width: f64,
    pub card_height: f64,
    pub truncated: bool,
}
