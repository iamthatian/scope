//! Derived Org-mode / Outline-mode heading hierarchy and section transformations
//! (V3 Part VI — Sections 19–26).
use super::node::*;
use crate::Result;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::ops::Range;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct OutlineSection {
    pub heading_id: NodeId,
    pub level: u8,
    pub parent: Option<NodeId>,
    pub children: Vec<NodeId>,
    /// Half-open index range `[start..end)` in `DocumentV3.nodes`.
    pub node_range: Range<usize>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct OutlineIndex {
    pub sections: Vec<OutlineSection>,
    #[serde(skip)]
    by_id: HashMap<NodeId, usize>,
}

impl OutlineIndex {
    /// Derives the logical outline hierarchy from top-level `Heading` nodes in `doc`.
    /// Headings inside containers (e.g. Callout/Blockquote) are scoped to their container
    /// and do not act as global document section boundaries (V3 Section 20.2).
    pub fn derive(doc: &DocumentV3) -> Self {
        let mut sections: Vec<OutlineSection> = Vec::new();
        let mut by_id: HashMap<NodeId, usize> = HashMap::new();
        // Stack of open section indices in `sections` (monotonically increasing heading level).
        let mut stack: Vec<usize> = Vec::new();

        for (node_idx, node) in doc.nodes.iter().enumerate() {
            let NodeKind::Heading { level, .. } = &node.kind else {
                continue;
            };
            while let Some(&top) = stack.last() {
                if sections[top].level >= *level {
                    sections[top].node_range.end = node_idx;
                    stack.pop();
                } else {
                    break;
                }
            }
            let parent = stack.last().map(|&p| sections[p].heading_id.clone());
            let sec_idx = sections.len();
            if let Some(&p) = stack.last() {
                sections[p].children.push(node.id.clone());
            }
            by_id.insert(node.id.clone(), sec_idx);
            sections.push(OutlineSection {
                heading_id: node.id.clone(),
                level: *level,
                parent,
                children: Vec::new(),
                node_range: node_idx..doc.nodes.len(),
            });
            stack.push(sec_idx);
        }
        // Remaining open sections extend to the end of the document.
        while let Some(top) = stack.pop() {
            sections[top].node_range.end = doc.nodes.len();
        }
        Self { sections, by_id }
    }

    pub fn section(&self, heading_id: &NodeId) -> Option<&OutlineSection> {
        self.by_id.get(heading_id).map(|&i| &self.sections[i])
    }

    /// Returns the innermost heading section containing top-level node index `idx`,
    /// or `None` if `idx` is in the root preamble before the first heading.
    pub fn section_at_index(&self, idx: usize) -> Option<&OutlineSection> {
        self.sections
            .iter()
            .rev()
            .find(|s| s.node_range.contains(&idx))
    }

    pub fn ancestors(&self, heading_id: &NodeId) -> Vec<NodeId> {
        let mut out = Vec::new();
        let mut cur = self.section(heading_id).and_then(|s| s.parent.clone());
        while let Some(pid) = cur {
            out.push(pid.clone());
            cur = self.section(&pid).and_then(|s| s.parent.clone());
        }
        out.reverse();
        out
    }

    pub fn siblings(&self, heading_id: &NodeId) -> Vec<NodeId> {
        let Some(sec) = self.section(heading_id) else {
            return Vec::new();
        };
        if let Some(parent_id) = &sec.parent {
            self.section(parent_id)
                .map(|p| p.children.clone())
                .unwrap_or_default()
        } else {
            self.sections
                .iter()
                .filter(|s| s.parent.is_none())
                .map(|s| s.heading_id.clone())
                .collect()
        }
    }

    pub fn prev_sibling(&self, heading_id: &NodeId) -> Option<NodeId> {
        let sibs = self.siblings(heading_id);
        let pos = sibs.iter().position(|id| id == heading_id)?;
        pos.checked_sub(1).map(|i| sibs[i].clone())
    }

    pub fn next_sibling(&self, heading_id: &NodeId) -> Option<NodeId> {
        let sibs = self.siblings(heading_id);
        let pos = sibs.iter().position(|id| id == heading_id)?;
        sibs.get(pos + 1).cloned()
    }

    pub fn is_descendant(&self, candidate: &NodeId, ancestor: &NodeId) -> bool {
        candidate == ancestor || self.ancestors(candidate).iter().any(|a| a == ancestor)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum SectionDestination {
    Before(NodeId),
    After(NodeId),
    FirstChildOf(NodeId),
    LastChildOf(NodeId),
    RootStart,
    RootEnd,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum OutlineCommand {
    MoveUp(NodeId),
    MoveDown(NodeId),
    Promote(NodeId),
    Demote(NodeId),
    Relocate {
        section: NodeId,
        destination: SectionDestination,
    },
}

/// Executes an atomic structural outline command on `doc`, validating all invariants
/// (bounds, no self-nesting, valid heading levels `1..=6`) before mutating `doc`.
pub fn apply_outline_command(doc: &mut DocumentV3, cmd: OutlineCommand) -> Result<()> {
    let index = OutlineIndex::derive(doc);
    match cmd {
        OutlineCommand::MoveUp(id) => {
            let prev = index
                .prev_sibling(&id)
                .ok_or("No preceding sibling section")?;
            relocate_range(doc, &index, &id, SectionDestination::Before(prev), 0)
        }
        OutlineCommand::MoveDown(id) => {
            let next = index
                .next_sibling(&id)
                .ok_or("No following sibling section")?;
            relocate_range(doc, &index, &id, SectionDestination::After(next), 0)
        }
        OutlineCommand::Promote(id) => {
            let sec = index.section(&id).ok_or("Unknown heading section")?;
            if sec.level <= 1 {
                return Err("Cannot promote top-level heading".into());
            }
            // V3 Section 24.1: structural promotion lifts the section immediately after
            // its former parent's complete section so following siblings keep their parent!
            let dest = if let Some(parent_id) = sec.parent.clone() {
                SectionDestination::After(parent_id)
            } else {
                // Already root-level (e.g. skipped-level H2 at root): decrement levels in place.
                adjust_heading_levels(&mut doc.nodes[sec.node_range.clone()], -1)?;
                return Ok(());
            };
            relocate_range(doc, &index, &id, dest, -1)
        }
        OutlineCommand::Demote(id) => {
            let sec = index.section(&id).ok_or("Unknown heading section")?;
            let prev = index
                .prev_sibling(&id)
                .ok_or("No preceding sibling to demote under")?;
            // Validate max descendant heading level <= 5 before mutating!
            let max_level = max_heading_level(&doc.nodes[sec.node_range.clone()]);
            if max_level >= 6 {
                return Err("Demotion would exceed maximum heading level 6".into());
            }
            relocate_range(doc, &index, &id, SectionDestination::LastChildOf(prev), 1)
        }
        OutlineCommand::Relocate {
            section,
            destination,
        } => relocate_range(doc, &index, &section, destination, 0),
    }
}

fn max_heading_level(nodes: &[Node]) -> u8 {
    nodes
        .iter()
        .filter_map(|n| match &n.kind {
            NodeKind::Heading { level, .. } => Some(*level),
            _ => None,
        })
        .max()
        .unwrap_or(1)
}

fn min_heading_level(nodes: &[Node]) -> u8 {
    nodes
        .iter()
        .filter_map(|n| match &n.kind {
            NodeKind::Heading { level, .. } => Some(*level),
            _ => None,
        })
        .min()
        .unwrap_or(1)
}

fn adjust_heading_levels(nodes: &mut [Node], delta: i8) -> Result<()> {
    if delta == 0 {
        return Ok(());
    }
    if delta < 0 && min_heading_level(nodes) as i8 + delta < 1 {
        return Err("Heading level would drop below 1".into());
    }
    if delta > 0 && max_heading_level(nodes) as i8 + delta > 6 {
        return Err("Heading level would exceed 6".into());
    }
    for node in nodes.iter_mut() {
        if let NodeKind::Heading { level, .. } = &mut node.kind {
            *level = (*level as i8 + delta) as u8;
        }
    }
    Ok(())
}

fn relocate_range(
    doc: &mut DocumentV3,
    index: &OutlineIndex,
    section_id: &NodeId,
    destination: SectionDestination,
    level_delta: i8,
) -> Result<()> {
    let sec = index.section(section_id).ok_or("Unknown heading section")?;
    let src = sec.node_range.clone();

    // Validate heading level adjustment BEFORE mutating `doc`.
    if level_delta < 0 && min_heading_level(&doc.nodes[src.clone()]) as i8 + level_delta < 1 {
        return Err("Heading level would drop below 1".into());
    }
    if level_delta > 0 && max_heading_level(&doc.nodes[src.clone()]) as i8 + level_delta > 6 {
        return Err("Heading level would exceed 6".into());
    }

    let raw_insert_idx = match &destination {
        SectionDestination::RootStart => 0,
        SectionDestination::RootEnd => doc.nodes.len(),
        SectionDestination::Before(target_id) => {
            if let Some(target_sec) = index.section(target_id) {
                if index.is_descendant(target_id, section_id) {
                    return Err("Cannot move a section relative to itself or its descendant".into());
                }
                target_sec.node_range.start
            } else if let Some(node_idx) = doc.nodes.iter().position(|n| &n.id == target_id) {
                if src.contains(&node_idx) {
                    return Err("Cannot move a section relative to a node inside itself".into());
                }
                node_idx
            } else {
                return Err("Unknown destination section or node".into());
            }
        }
        SectionDestination::After(target_id) => {
            if let Some(target_sec) = index.section(target_id) {
                if index.is_descendant(target_id, section_id) {
                    return Err("Cannot move a section relative to itself or its descendant".into());
                }
                target_sec.node_range.end
            } else if let Some(node_idx) = doc.nodes.iter().position(|n| &n.id == target_id) {
                if src.contains(&node_idx) {
                    return Err("Cannot move a section relative to a node inside itself".into());
                }
                node_idx + 1
            } else {
                return Err("Unknown destination section or node".into());
            }
        }
        SectionDestination::FirstChildOf(parent_id) => {
            if index.is_descendant(parent_id, section_id) {
                return Err("Cannot nest a section inside itself or its descendant".into());
            }
            let parent = index
                .section(parent_id)
                .ok_or("Unknown destination parent")?;
            if let Some(first_child) = parent.children.first() {
                index.section(first_child).unwrap().node_range.start
            } else {
                parent.node_range.end
            }
        }
        SectionDestination::LastChildOf(parent_id) => {
            if index.is_descendant(parent_id, section_id) {
                return Err("Cannot nest a section inside itself or its descendant".into());
            }
            index
                .section(parent_id)
                .ok_or("Unknown destination parent")?
                .node_range
                .end
        }
    };

    // Perform atomic slice move + level adjustment.
    let mut moved: Vec<Node> = doc.nodes.drain(src.clone()).collect();
    adjust_heading_levels(&mut moved, level_delta)?;
    let adjusted_idx = if raw_insert_idx > src.start {
        raw_insert_idx.saturating_sub(src.len())
    } else {
        raw_insert_idx
    };
    let clamped = adjusted_idx.min(doc.nodes.len());
    doc.nodes.splice(clamped..clamped, moved);
    Ok(())
}
