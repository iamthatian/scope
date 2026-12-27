//! Input offsets are UTF-16 code units, as used by TextKit.
use serde::{Deserialize, Serialize};
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[cfg_attr(feature = "schema", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub enum Surface {
    Capture,
    Title,
    Body,
    Search,
}
#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[cfg_attr(feature = "schema", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub enum Kind {
    Tag,
    Destination,
    Priority,
    Person,
    Reference,
    Command,
    Blocked,
    Related,
    Duplicate,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[cfg_attr(feature = "schema", derive(schemars::JsonSchema))]
#[serde(deny_unknown_fields)]
pub struct Candidate {
    pub kind: Kind,
    pub id: String,
    pub name: String,
    pub domain: Domain,
    pub tags: Option<Vec<String>>,
    pub destination: Option<String>,
}
use crate::Domain;
