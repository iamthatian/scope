//! Portable canvas interchange. The Notes storage adapter keeps independent
//! b:<id> registers. Ordering is an element property, never an array register.
use crate::{markdown::valid_key, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashSet;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CanvasDocument {
    pub version: u32,
    pub id: String,
    pub mode: Mode,
    pub background: Background,
    pub extent: Option<[f64; 2]>,
    pub elements: Vec<Element>,
}

#[derive(Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Mode {
    Whiteboard,
    Sketch,
    Journal,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Background {
    Paper,
    White,
    Transparent,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Element {
    pub id: String,
    pub order: i64,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub content: Content,
    #[serde(rename = "groupID", skip_serializing_if = "Option::is_none")]
    pub group_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub scale: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rotation: Option<f64>,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub enum Content {
    Text {
        value: String,
    },
    Reference {
        note: String,
        text: String,
    },
    Image {
        asset: String,
        drawing: Option<String>,
        text: String,
    },
    Connector {
        source: String,
        target: String,
    },
    Ink {
        points: Vec<[f64; 2]>,
        pressure: Option<Vec<f64>>,
        weight: f64,
        pigment: String,
        marker: bool,
        text: String,
    },
    Shape {
        kind: Shape,
        points: Vec<[f64; 2]>,
        weight: f64,
        pigment: String,
        text: String,
    },
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Shape {
    Rectangle,
    Ellipse,
    Line,
    Arrow,
    Label,
}

fn coordinate(n: f64) -> bool {
    n.is_finite() && n.abs() < 1e7
}
fn identifier(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 128
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-_:".contains(&b))
}

pub(crate) fn valid_placement(
    group: Option<&str>,
    scale: Option<f64>,
    rotation: Option<f64>,
) -> bool {
    group.is_none_or(identifier)
        && scale.is_none_or(|s| (0.1..=10.).contains(&s))
        && rotation.is_none_or(|a| a.abs() <= std::f64::consts::TAU)
}

impl CanvasDocument {
    pub fn read(data: &str) -> Result<Self> {
        let mut doc: Self = serde_json::from_str(data)?;
        if doc.version != 1 || !identifier(&doc.id) {
            return Err("Unsupported canvas version or identity".into());
        }
        if doc
            .extent
            .is_some_and(|size| size.iter().any(|&v| !coordinate(v) || v <= 0.))
        {
            return Err("Invalid canvas extent".into());
        }
        let mut ids = HashSet::new();
        for e in &doc.elements {
            if !identifier(&e.id)
                || !valid_placement(e.group_id.as_deref(), e.scale, e.rotation)
                || !ids.insert(&e.id)
                || !coordinate(e.x)
                || !coordinate(e.y)
                || !(0.0..=2e7).contains(&e.width)
                || !(0.0..=2e7).contains(&e.height)
            {
                return Err("Invalid canvas element".into());
            }
            let valid = match &e.content {
                Content::Text { value } => value.len() <= 65536,
                Content::Reference { note, text } => identifier(note) && text.len() <= 65536,
                Content::Image {
                    asset,
                    drawing,
                    text,
                } => {
                    valid_key(asset)
                        && drawing.as_deref().is_none_or(valid_key)
                        && text.len() <= 65536
                }
                // A concurrent deletion can temporarily leave an unresolved endpoint.
                Content::Connector { source, target } => {
                    source != target && identifier(source) && identifier(target)
                }
                Content::Ink {
                    points,
                    pressure,
                    weight,
                    pigment,
                    ..
                } => {
                    valid_path(points, *weight, pigment)
                        && pressure.as_ref().is_none_or(|p| {
                            p.len() == points.len() && p.iter().all(|v| (0.0..=1.0).contains(v))
                        })
                }
                Content::Shape {
                    points,
                    weight,
                    pigment,
                    ..
                } => valid_path(points, *weight, pigment),
            };
            if !valid {
                return Err("Invalid canvas content".into());
            }
        }
        doc.elements
            .sort_unstable_by(|a, b| a.order.cmp(&b.order).then_with(|| a.id.cmp(&b.id)));
        Ok(doc)
    }
}

fn valid_path(points: &[[f64; 2]], width: f64, pigment: &str) -> bool {
    (0.5..=32.).contains(&width)
        && !points.is_empty()
        && points.iter().flatten().copied().all(coordinate)
        && matches!(
            pigment,
            "black" | "ink" | "red" | "orange" | "green" | "blue" | "purple"
        )
}

/// A legacy card and a typed image use the same two domain-owned blobs.
pub fn assets(board: &Value) -> impl Iterator<Item = &str> {
    board
        .as_object()
        .into_iter()
        .flat_map(|m| m.values())
        .flat_map(|card| [card["image"].as_str(), card["drawing"].as_str()])
        .flatten()
}
