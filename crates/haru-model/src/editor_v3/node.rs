//! Typed hierarchical V3 semantic document nodes and inline marks.
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Clone, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub struct NodeId(pub String);

impl NodeId {
    pub fn new(id: impl Into<String>) -> Self {
        Self(id.into())
    }
    pub fn as_str(&self) -> &str {
        &self.0
    }
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum MarkKind {
    Bold,
    Italic,
    Underline,
    Strike,
    Code,
    Highlight {
        color: String,
    },
    TextColor {
        color: String,
    },
    Link {
        url: String,
        #[serde(default)]
        title: Option<String>,
    },
    EntityRef {
        target: String,
    },
    Superscript,
    Subscript,
    InlineMath {
        value: String,
    },
    Footnote {
        value: String,
    },
    Wiki {
        target: String,
    },
    Term {
        value: String,
    },
    Definition {
        value: String,
    },
    Html {
        value: String,
    },
    Image {
        source: String,
    },
    Native {
        name: String,
        value: String,
    },
    Object {
        id: String,
        object: InlineObject,
    },
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum InlineObject {
    Media { attachment: String },
    Image { source: String },
    Equation { source: String },
    Diagram { source: String },
}

/// Inline formatting mark using UTF-16 code-unit offsets (matching TextKit & Haru V2).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct InlineMark {
    pub start: usize,
    pub length: usize,
    pub kind: MarkKind,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct TextContent {
    pub text: String,
    #[serde(default)]
    pub marks: Vec<InlineMark>,
}

impl TextContent {
    pub fn plain(text: impl Into<String>) -> Self {
        Self {
            text: text.into(),
            marks: Vec::new(),
        }
    }

    pub fn utf16_len(&self) -> usize {
        self.text.encode_utf16().count()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TableAlignment {
    Left,
    Right,
    Center,
    None,
}

impl TableAlignment {
    pub fn from_code(code: &str) -> Option<Self> {
        match code {
            "l" => Some(Self::Left),
            "r" => Some(Self::Right),
            "c" => Some(Self::Center),
            "n" => Some(Self::None),
            _ => None,
        }
    }
    pub fn as_code(self) -> &'static str {
        match self {
            Self::Left => "l",
            Self::Right => "r",
            Self::Center => "c",
            Self::None => "n",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct TableColumn {
    pub id: NodeId,
    pub alignment: TableAlignment,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub width: Option<f64>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TableCell {
    pub id: NodeId,
    pub content: TextContent,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TableRow {
    pub id: NodeId,
    pub cells: Vec<TableCell>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CalloutVariant {
    Note,
    Tip,
    Important,
    Warning,
    Caution,
    Custom(String),
}

impl CalloutVariant {
    pub fn from_quote_value(v: &str) -> Option<Self> {
        match v {
            "NOTE" => Some(Self::Note),
            "TIP" => Some(Self::Tip),
            "IMPORTANT" => Some(Self::Important),
            "WARNING" => Some(Self::Warning),
            "CAUTION" => Some(Self::Caution),
            _ => None,
        }
    }
    pub fn as_quote_value(&self) -> &str {
        match self {
            Self::Note => "NOTE",
            Self::Tip => "TIP",
            Self::Important => "IMPORTANT",
            Self::Warning => "WARNING",
            Self::Caution => "CAUTION",
            Self::Custom(s) => s.as_str(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum NodeKind {
    Paragraph {
        content: TextContent,
    },
    Heading {
        level: u8,
        content: TextContent,
        #[serde(skip_serializing_if = "Option::is_none")]
        attrs: Option<String>,
    },
    BulletList {
        items: Vec<Node>,
    },
    OrderedList {
        start: u32,
        items: Vec<Node>,
    },
    Checklist {
        items: Vec<Node>,
    },
    ListItem {
        #[serde(skip_serializing_if = "Option::is_none")]
        checked: Option<bool>,
        children: Vec<Node>,
    },
    Blockquote {
        #[serde(skip_serializing_if = "Option::is_none")]
        attribution: Option<String>,
        children: Vec<Node>,
    },
    Callout {
        variant: CalloutVariant,
        children: Vec<Node>,
    },
    /// First-class recursively nested disclosure container. `children[0]` is
    /// always the editable title paragraph; the remaining children are the body.
    Section {
        children: Vec<Node>,
    },
    CodeBlock {
        language: String,
        source: String,
    },
    Divider,
    Table {
        columns: Vec<TableColumn>,
        header: TableRow,
        rows: Vec<TableRow>,
    },
    Image {
        #[serde(skip_serializing_if = "Option::is_none")]
        attachment: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        source: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        caption: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        alt: Option<String>,
    },
    Video {
        attachment: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        caption: Option<String>,
    },
    Audio {
        attachment: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        caption: Option<String>,
    },
    File {
        attachment: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        title: Option<String>,
    },
    Equation {
        source: String,
        display: bool,
    },
    Diagram {
        language: String,
        source: String,
    },
    Bookmark {
        url: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        title: Option<String>,
    },
    EntityEmbed {
        entity_id: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        attachment: Option<String>,
    },
    Drawing {
        attachment: String,
    },
    Custom {
        extension_id: String,
        schema_version: u32,
        state: Value,
        fallback: String,
    },
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct NativeLayout {
    /// Stable line identities and presentation details absent from semantic text.
    pub lines: Vec<NativeLine>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct NativeLine {
    pub id: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub prefix: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub marks: Vec<crate::rich::Run>,
    /// Marks belonging to the line break, anchored to the end across edits.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub terminator: Vec<crate::rich::Run>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Node {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub native: Option<NativeLayout>,
    pub id: NodeId,
    #[serde(flatten)]
    pub kind: NodeKind,
}

impl Node {
    pub fn paragraph(id: impl Into<String>, text: impl Into<String>) -> Self {
        Self {
            native: None,
            id: NodeId::new(id),
            kind: NodeKind::Paragraph {
                content: TextContent::plain(text),
            },
        }
    }

    pub fn heading(id: impl Into<String>, level: u8, text: impl Into<String>) -> Self {
        Self {
            native: None,
            id: NodeId::new(id),
            kind: NodeKind::Heading {
                level,
                content: TextContent::plain(text),
                attrs: None,
            },
        }
    }

    pub fn text_content(&self) -> Option<&TextContent> {
        match &self.kind {
            NodeKind::Paragraph { content } | NodeKind::Heading { content, .. } => Some(content),
            _ => None,
        }
    }

    pub fn text_content_mut(&mut self) -> Option<&mut TextContent> {
        match &mut self.kind {
            NodeKind::Paragraph { content } | NodeKind::Heading { content, .. } => Some(content),
            _ => None,
        }
    }

    pub fn children(&self) -> Option<&[Node]> {
        match &self.kind {
            NodeKind::BulletList { items }
            | NodeKind::OrderedList { items, .. }
            | NodeKind::Checklist { items } => Some(items),
            NodeKind::ListItem { children, .. }
            | NodeKind::Blockquote { children, .. }
            | NodeKind::Callout { children, .. }
            | NodeKind::Section { children } => Some(children),
            _ => None,
        }
    }

    pub fn children_mut(&mut self) -> Option<&mut Vec<Node>> {
        match &mut self.kind {
            NodeKind::BulletList { items }
            | NodeKind::OrderedList { items, .. }
            | NodeKind::Checklist { items } => Some(items),
            NodeKind::ListItem { children, .. }
            | NodeKind::Blockquote { children, .. }
            | NodeKind::Callout { children, .. }
            | NodeKind::Section { children } => Some(children),
            _ => None,
        }
    }

    /// Creates a section whose first child is its title paragraph.
    pub fn section(
        id: impl Into<String>,
        title_id: impl Into<String>,
        title: impl Into<String>,
        body: Vec<Node>,
    ) -> Self {
        let mut children = vec![Node::paragraph(title_id, title)];
        children.extend(body);
        Self {
            native: None,
            id: NodeId::new(id),
            kind: NodeKind::Section { children },
        }
    }
}

/// Canonical V3 hierarchical semantic document.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct DocumentV3 {
    pub version: u32,
    pub nodes: Vec<Node>,
}

impl DocumentV3 {
    pub const VERSION: u32 = 3;

    pub fn new(nodes: Vec<Node>) -> Self {
        Self {
            version: Self::VERSION,
            nodes,
        }
    }

    /// Looks up a node anywhere in the tree by its stable `NodeId`.
    pub fn find_node(&self, id: &NodeId) -> Option<&Node> {
        fn walk<'a>(nodes: &'a [Node], id: &NodeId) -> Option<&'a Node> {
            for n in nodes {
                if &n.id == id {
                    return Some(n);
                }
                if let Some(kids) = n.children() {
                    if let Some(found) = walk(kids, id) {
                        return Some(found);
                    }
                }
            }
            None
        }
        walk(&self.nodes, id)
    }

    /// Finds the parent ID and child index of `id`.
    pub fn find_parent(&self, id: &NodeId) -> Option<(Option<NodeId>, usize)> {
        fn walk(
            nodes: &[Node],
            parent: Option<&NodeId>,
            id: &NodeId,
        ) -> Option<(Option<NodeId>, usize)> {
            for (index, node) in nodes.iter().enumerate() {
                if &node.id == id {
                    return Some((parent.cloned(), index));
                }
                if let Some(children) = node.children() {
                    if let Some(found) = walk(children, Some(&node.id), id) {
                        return Some(found);
                    }
                }
            }
            None
        }
        walk(&self.nodes, None, id)
    }

    /// Finds the nearest enclosing section (including `id` itself when it is a
    /// section) and the path of ancestor node IDs above it.
    pub fn find_section_ancestor(&self, id: &NodeId) -> Option<(&Node, Vec<NodeId>)> {
        fn walk<'a>(
            nodes: &'a [Node],
            id: &NodeId,
            path: &mut Vec<&'a Node>,
        ) -> Option<(&'a Node, Vec<NodeId>)> {
            for node in nodes {
                if &node.id == id {
                    if matches!(node.kind, NodeKind::Section { .. }) {
                        return Some((node, path.iter().map(|p| p.id.clone()).collect()));
                    }
                    let position = path
                        .iter()
                        .rposition(|parent| matches!(parent.kind, NodeKind::Section { .. }))?;
                    let section = path[position];
                    return Some((
                        section,
                        path[..position].iter().map(|p| p.id.clone()).collect(),
                    ));
                }
                if let Some(children) = node.children() {
                    path.push(node);
                    if let Some(found) = walk(children, id, path) {
                        return Some(found);
                    }
                    path.pop();
                }
            }
            None
        }
        walk(&self.nodes, id, &mut Vec::new())
    }
}
