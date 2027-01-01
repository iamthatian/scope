//! Canonical v2 blocks. TextKit and Loro use different coordinate systems.
//! Only this boundary converts between block-local and document UTF-16 offsets.
use super::{json, BTreeMap, Deserialize, Result, Run, Serialize, Value};
use std::collections::HashSet;
mod transfer;
pub use transfer::{export_fragment, validate_fragment};

#[derive(Serialize, Deserialize, PartialEq, Debug, Clone, Copy)]
#[serde(rename_all = "camelCase")]
enum Kind {
    Paragraph,
    Heading,
    Quote,
    List,
    Code,
    Divider,
    Table,
    Equation,
    Diagram,
    Media,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Block {
    id: String,
    kind: Kind,
    text: String,
    marks: Vec<Run>,
    objects: Vec<Object>,
}

#[derive(Serialize, Deserialize)]
struct Object {
    id: String,
    offset: usize,
    #[serde(flatten)]
    content: Content,
}
#[derive(Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", deny_unknown_fields)]
enum Content {
    Media { attachment: String },
    Image { source: String },
    Equation { source: String },
    Diagram { source: String },
    Table { table: Table },
}
#[derive(Serialize, Deserialize)]
struct Table {
    alignments: Vec<String>,
    header: Row,
    rows: Vec<Row>,
    #[serde(skip_serializing_if = "Option::is_none")]
    widths: Option<BTreeMap<String, f64>>,
}
#[derive(Serialize, Deserialize)]
struct Row {
    cells: Vec<Cell>,
}
#[derive(Serialize, Deserialize)]
struct Cell {
    text: String,
    runs: Vec<Run>,
}

impl Table {
    fn validate(&self) -> Result<()> {
        let n = self.alignments.len();
        if n == 0
            || self
                .alignments
                .iter()
                .any(|a| !matches!(a.as_str(), "l" | "r" | "c" | "n"))
        {
            return Err("Invalid table alignment".into());
        }
        if let Some(widths) = &self.widths {
            for (i, w) in widths {
                if i.parse::<usize>().unwrap_or(n) >= n || *w <= 0.0 {
                    return Err("Invalid table width".into());
                }
            }
        }
        for row in std::iter::once(&self.header).chain(&self.rows) {
            if row.cells.len() != n {
                return Err("Invalid table row".into());
            }
            for c in &row.cells {
                validate_marks(&c.text, &mut c.runs.clone())?;
            }
        }
        Ok(())
    }
    fn markdown(&self) -> String {
        let line = |cells: Vec<String>| format!("| {} |", cells.join(" | "));
        let row = |r: &Row| {
            line(
                r.cells
                    .iter()
                    .map(|c| {
                        let mut doc = json!({"body":c.text});
                        set_runs(&mut doc, c.runs.clone());
                        super::export(&doc)["body"]
                            .as_str()
                            .unwrap_or_default()
                            .replace('|', "\\|")
                            .replace('\n', "<br>")
                    })
                    .collect(),
            )
        };
        let sep = line(
            self.alignments
                .iter()
                .map(|a| {
                    match a.as_str() {
                        "l" => ":---",
                        "r" => "---:",
                        "c" => ":---:",
                        _ => "---",
                    }
                    .into()
                })
                .collect(),
        );
        [row(&self.header), sep]
            .into_iter()
            .chain(self.rows.iter().map(row))
            .collect::<Vec<_>>()
            .join("\n")
    }
}
pub(super) fn payload(s: &str) -> Option<String> {
    serde_json::from_str::<String>(s)
        .ok()
        .or_else(|| serde_json::from_str::<Table>(s).ok().map(|t| t.markdown()))
}

impl Block {
    fn classify(&self) -> Kind {
        if let Some(obj) = self
            .objects
            .first()
            .filter(|o| o.offset == 0 && self.text.trim_end_matches('\n') == "\u{fffc}")
        {
            return match obj.content {
                Content::Table { .. } => Kind::Table,
                Content::Equation { .. } => Kind::Equation,
                Content::Diagram { .. } => Kind::Diagram,
                _ => Kind::Media,
            };
        }
        for (key, k) in [
            ("heading", Kind::Heading),
            ("quote", Kind::Quote),
            ("fence", Kind::Code),
            ("rule", Kind::Divider),
            ("tableHeader", Kind::Table),
            ("tableRow", Kind::Table),
        ] {
            if self.marks.iter().any(|r| r.kind == key && r.start == 0) {
                return k;
            }
        }
        let s = self.text.trim_start_matches([' ', '\t']);
        if ["• ", "☐ ", "☑ ", "- ", "* "]
            .iter()
            .any(|p| s.starts_with(p))
            || s.split_once(". ")
                .is_some_and(|(n, _)| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
        {
            Kind::List
        } else {
            Kind::Paragraph
        }
    }
}
fn validate_marks(text: &str, runs: &mut [Run]) -> Result<()> {
    let mut boundaries = vec![true];
    for c in text.chars() {
        if c.len_utf16() == 2 {
            boundaries.push(false)
        }
        boundaries.push(true)
    }
    runs.sort_by(|a, b| a.kind.cmp(&b.kind).then(a.start.cmp(&b.start)));
    let mut last = ("", 0);
    for r in runs {
        let end = r
            .start
            .checked_add(r.length)
            .ok_or("Invalid document range")?;
        if matches!(r.kind.as_str(), "blockId" | "objectId")
            || r.kind == "payload"
            || !super::KINDS.contains(&r.kind.as_str())
            || r.length == 0
            || end >= boundaries.len()
            || !boundaries[r.start]
            || !boundaries[end]
            || (last.0 == r.kind && r.start < last.1)
            || r.value.contains(['\n', '\r'])
        {
            return Err("Invalid rich document run".into());
        }
        last = (&r.kind, end);
    }
    Ok(())
}

pub fn runs(row: &Value) -> Result<Vec<Run>> {
    project(row, false)
}
pub fn replica_runs(row: &Value) -> Result<Vec<Run>> {
    project(row, true)
}
fn project(row: &Value, anchors: bool) -> Result<Vec<Run>> {
    if row.get("richRuns").is_some() {
        return Err("Global rich runs are not supported".into());
    }
    if row.get("richVersion").is_none() && row.get("richBlocks").is_none() {
        return Ok(vec![]);
    }
    if row["richVersion"] == 3 {
        let doc: crate::editor_v3::DocumentV3 =
            serde_json::from_value(row["richDocumentV3"].clone())?;
        crate::editor_v3::validate(&doc)?;
        let mut native = json!({"body":row["body"], "embeds":row["embeds"], "richVersion":2});
        native["richBlocks"] =
            crate::editor_v3::v2::project_to_v2(&doc, crate::field(row, "body")?)?
                .ok_or("Unsupported native document projection")?;
        return project(&native, anchors);
    }
    if row["richVersion"] != 2 {
        return Err("Unsupported rich document version".into());
    }
    let blocks = Vec::<Block>::deserialize(&row["richBlocks"])?;
    let body = crate::field(row, "body")?;
    let mut media = crate::attachments::embeds(row)
        .into_iter()
        .collect::<BTreeMap<_, _>>();
    let mut ids = HashSet::new();
    let (mut byte, mut start) = (0, 0);
    let mut result = vec![];
    let n = blocks.len();
    for (i, mut b) in blocks.into_iter().enumerate() {
        if b.id.is_empty()
            || !ids.insert(b.id.clone())
            || b.classify() != b.kind
            || !body[byte..].starts_with(&b.text)
            || b.text.ends_with('\n') != (i + 1 < n)
            || b.text.strip_suffix('\n').unwrap_or(&b.text).contains('\n')
        {
            return Err("Invalid semantic block".into());
        }
        validate_marks(&b.text, &mut b.marks)?;
        byte += b.text.len();
        let units: Vec<_> = b.text.encode_utf16().collect();
        if anchors && !units.is_empty() {
            result.push(Run {
                kind: "blockId".into(),
                start,
                length: units.len(),
                value: b.id,
            })
        }
        let mut prev = None;
        for obj in b.objects {
            if obj.id.is_empty()
                || !ids.insert(obj.id.clone())
                || units.get(obj.offset) != Some(&0xfffc)
                || prev.is_some_and(|p| p >= obj.offset)
            {
                return Err("Invalid semantic object".into());
            }
            prev = Some(obj.offset);
            let at = start + obj.offset;
            if anchors {
                result.push(Run {
                    kind: "objectId".into(),
                    start: at,
                    length: 1,
                    value: obj.id,
                })
            }
            let has = |kind: &str| {
                b.marks.iter().any(|r| {
                    r.kind == kind && r.start <= obj.offset && obj.offset < r.start + r.length
                })
            };
            let value = match obj.content {
                Content::Media { attachment } if media.remove(&at) == Some(attachment.clone()) => {
                    continue
                }
                Content::Table { table } if has("tableHeader") => {
                    table.validate()?;
                    serde_json::to_string(&table)?
                }
                Content::Image { source } if has("image") => serde_json::to_string(&source)?,
                Content::Equation { source } if has("math") || has("fence") => {
                    serde_json::to_string(&source)?
                }
                Content::Diagram { source } if has("fence") => serde_json::to_string(&source)?,
                _ => return Err("Mismatched semantic object".into()),
            };
            result.push(Run {
                kind: "payload".into(),
                start: at,
                length: 1,
                value,
            });
        }
        for mut mark in b.marks {
            mark.start += start;
            result.push(mark)
        }
        start += units.len()
    }
    if n == 0 || byte != body.len() || !media.is_empty() {
        return Err("Document projection mismatch".into());
    }
    result.sort_by(|a, b| a.kind.cmp(&b.kind).then(a.start.cmp(&b.start)));
    result.dedup_by(|next, prev| {
        if next.kind != "payload"
            && prev.kind == next.kind
            && prev.value == next.value
            && prev.start + prev.length == next.start
        {
            prev.length += next.length;
            true
        } else {
            false
        }
    });
    Ok(result)
}

// Rebuild blocks after a native projection, fragment splice or CRDT merge.
// A surviving span carries its identity across an insertion or a move.
pub fn set_runs(row: &mut Value, runs: Vec<Run>) {
    let body = row["body"].as_str().unwrap_or_default();
    let mut starts = vec![];
    let mut pos = 0;
    let mut blocks = body
        .split_inclusive('\n')
        .chain(body.ends_with('\n').then_some(""))
        .chain(body.is_empty().then_some(""))
        .map(|text| {
            starts.push(pos);
            pos += text.encode_utf16().count();
            Block {
                id: String::new(),
                kind: Kind::Paragraph,
                text: text.into(),
                marks: vec![],
                objects: vec![],
            }
        })
        .collect::<Vec<_>>();
    let mut payloads = BTreeMap::new();
    let mut object_ids = BTreeMap::new();
    let index = |at| starts.partition_point(|s| *s <= at) - 1;
    for r in runs {
        let end = r.start.saturating_add(r.length).min(pos);
        if r.start >= end {
            continue;
        }
        match r.kind.as_str() {
            "payload" => {
                for at in r.start..end {
                    payloads.insert(at, r.value.clone());
                }
                continue;
            }
            "objectId" => {
                object_ids.insert(r.start, r.value);
                continue;
            }
            _ => {}
        }
        let mut at = r.start;
        for i in index(at)..=index(end - 1) {
            let stop = end.min(*starts.get(i + 1).unwrap_or(&pos));
            if r.kind == "blockId" {
                if blocks[i].id.is_empty() {
                    blocks[i].id = r.value.clone()
                }
            } else {
                blocks[i].marks.push(Run {
                    start: at - starts[i],
                    length: stop - at,
                    ..r.clone()
                })
            }
            at = stop
        }
    }
    // Reserve surviving anchors before assigning IDs to new blocks. Inserting
    // a block at index zero must not claim the ID of the former first block.
    let reserved: HashSet<_> = blocks
        .iter()
        .map(|b| b.id.clone())
        .chain(object_ids.values().cloned())
        .collect();
    let mut ids = HashSet::new();
    let base = row["id"].as_str().unwrap_or("local");
    let mut unique = |id: String, kind: &str, i: usize| {
        if !id.is_empty() && ids.insert(id.clone()) {
            return id;
        }
        let mut id = format!("{kind}:{base}:{i}");
        while reserved.contains(&id) || !ids.insert(id.clone()) {
            id.push('_')
        }
        id
    };
    let mut objects = BTreeMap::new();
    for (at, id) in crate::attachments::embeds(row) {
        objects.insert(at, Content::Media { attachment: id });
    }
    for (at, v) in payloads {
        let i = index(at);
        let has = |key: &str| {
            blocks[i].marks.iter().any(|m| {
                m.kind == key && m.start <= at - starts[i] && at - starts[i] < m.start + m.length
            })
        };
        let content = if let Ok(table) = serde_json::from_str::<Table>(&v) {
            Content::Table { table }
        } else if let Ok(source) = serde_json::from_str::<String>(&v) {
            if has("image") {
                Content::Image { source }
            } else if has("math")
                || blocks[i].marks.iter().any(|m| {
                    m.kind == "fence"
                        && matches!(
                            m.value.to_ascii_lowercase().as_str(),
                            "math" | "mathjax" | "latex" | "tex"
                        )
                })
            {
                Content::Equation { source }
            } else {
                Content::Diagram { source }
            }
        } else {
            continue;
        };
        objects.insert(at, content);
    }
    for (at, content) in objects {
        let i = index(at);
        blocks[i].objects.push(Object {
            id: unique(object_ids.remove(&at).unwrap_or_default(), "o", at),
            offset: at - starts[i],
            content,
        });
    }
    for (i, b) in blocks.iter_mut().enumerate() {
        b.kind = b.classify();
        b.id = unique(std::mem::take(&mut b.id), "b", i);
    }
    row["richVersion"] = json!(2);
    row["richBlocks"] = json!(blocks);
}

// The Markdown parser exposes source offsets to clipboard callers. Collapse
// objects only when importing that projection into a persistent document.
pub(super) fn import_objects(
    body: &mut String,
    marks: &mut Vec<Run>,
    embeds: &mut [(usize, String)],
) -> Result<()> {
    if !marks
        .iter()
        .any(|m| matches!(m.kind.as_str(), "tableHeader" | "math" | "image" | "fence"))
    {
        return Ok(());
    }
    let chars: Vec<u16> = body.encode_utf16().collect();
    let mut replacements = BTreeMap::new();
    // Runs of a given kind do not overlap. Binary search each populated
    // style once per cell instead of walking the entire document per cell.
    let mut styles = BTreeMap::<&str, Vec<&Run>>::new();
    for r in marks
        .iter()
        .filter(|r| !matches!(r.kind.as_str(), "tableHeader" | "tableRow"))
    {
        styles.entry(&r.kind).or_default().push(r);
    }
    for ranges in styles.values_mut() {
        ranges.sort_by_key(|r| r.start);
    }
    let rows: BTreeMap<_, _> = marks
        .iter()
        .filter(|m| m.kind == "tableRow")
        .map(|m| (m.start, m))
        .collect();
    for m in marks.iter() {
        let mut end = m.start + m.length;
        if end > chars.len() || m.length == 0 {
            continue;
        }
        let value = match m.kind.as_str() {
            "tableHeader" => {
                let alignments: Vec<_> = m.value.chars().map(|c| c.to_string()).collect();
                let make_row = |r: &Run| {
                    let mut start = r.start;
                    let mut cells = vec![];
                    for slice in chars[r.start..r.start + r.length].split(|c| *c == 9) {
                        let end = start + slice.len();
                        let runs = styles
                            .values()
                            .flat_map(|ranges| {
                                let first = ranges.partition_point(|r| r.start + r.length <= start);
                                ranges[first..]
                                    .iter()
                                    .copied()
                                    .take_while(|r| r.start < end)
                            })
                            .filter_map(|r| {
                                let a = start.max(r.start);
                                let b = end.min(r.start + r.length);
                                (a < b).then(|| Run {
                                    start: a - start,
                                    length: b - a,
                                    ..r.clone()
                                })
                            })
                            .collect();
                        cells.push(Cell {
                            text: String::from_utf16_lossy(slice),
                            runs,
                        });
                        start = end + 1;
                    }
                    cells.resize_with(alignments.len().max(cells.len()), || Cell {
                        text: String::new(),
                        runs: vec![],
                    });
                    Row { cells }
                };
                let header = make_row(m);
                let mut body_rows = vec![];
                while let Some(row) = rows.get(&(end + 1)) {
                    body_rows.push(make_row(row));
                    end = row.start + row.length;
                }
                let table = Table {
                    alignments,
                    header,
                    rows: body_rows,
                    widths: None,
                };
                if table.validate().is_err() {
                    continue;
                }
                serde_json::to_string(&table)?
            }
            "image" | "math" | "fence" => {
                if m.kind == "fence"
                    && !matches!(
                        m.value.to_ascii_lowercase().as_str(),
                        "mermaid" | "math" | "mathjax" | "tex" | "latex"
                    )
                {
                    continue;
                }
                serde_json::to_string(&String::from_utf16_lossy(&chars[m.start..end]))?
            }
            _ => continue,
        };
        if !chars[m.start..end].contains(&0xfffc) {
            if m.kind == "tableHeader" || !replacements.contains_key(&m.start) {
                replacements.insert(m.start, (end, m.clone(), value));
            }
        }
    }
    if replacements.is_empty() {
        return Ok(());
    }
    let mut table_positions = HashSet::new();
    let mut map = vec![0; chars.len() + 1];
    let mut plain = vec![];
    let mut projected = vec![];
    let mut cursor = 0;
    for (start, (end, mut mark, value)) in replacements {
        if start < cursor {
            continue;
        }
        while cursor < start {
            map[cursor] = plain.len();
            plain.push(chars[cursor]);
            cursor += 1;
        }
        map[start..end].fill(plain.len());
        if mark.kind == "tableHeader" {
            table_positions.insert(plain.len());
        }
        mark.start = plain.len();
        mark.length = 1;
        projected.push(Run {
            kind: "payload".into(),
            start: plain.len(),
            length: 1,
            value,
        });
        projected.push(mark);
        plain.push(0xfffc);
        cursor = end;
    }
    while cursor < chars.len() {
        map[cursor] = plain.len();
        plain.push(chars[cursor]);
        cursor += 1;
    }
    map[cursor] = plain.len();
    for mut r in marks.drain(..) {
        let end = map[r.start + r.length];
        let start = map[r.start];
        if end <= start
            || (end == start + 1
                && plain[start] == 0xfffc
                && chars[r.start] != 0xfffc
                && (table_positions.contains(&start)
                    || !matches!(r.kind.as_str(), "title" | "wiki" | "url")))
        {
            continue;
        }
        r.start = start;
        r.length = end - start;
        projected.push(r)
    }
    for (offset, _) in embeds {
        *offset = map[*offset]
    }
    projected.sort_by(|a, b| a.kind.cmp(&b.kind).then(a.start.cmp(&b.start)));
    *marks = projected;
    *body = String::from_utf16_lossy(&plain);
    Ok(())
}

pub(crate) fn table_cells(block: &Value) -> impl Iterator<Item = &Value> {
    block["objects"]
        .as_array()
        .into_iter()
        .flatten()
        .flat_map(|o| {
            let t = &o["table"];
            std::iter::once(&t["header"]).chain(t["rows"].as_array().into_iter().flatten())
        })
        .flat_map(|r| r["cells"].as_array().into_iter().flatten())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn local_coordinates_and_identity() {
        let mut doc =
            json!({"id":"note","body":"🌱\nabc\n\u{fffc}","embeds":[{"offset":7,"id":"media"}]});
        set_runs(
            &mut doc,
            vec![Run {
                kind: "bold".into(),
                start: 0,
                length: 5,
                value: "1".into(),
            }],
        );
        assert!(doc.get("richRuns").is_none());
        assert_eq!(doc["richBlocks"][1]["marks"][0]["start"], 0);
        assert_eq!(doc["richBlocks"][1]["marks"][0]["length"], 2);
        assert_eq!(runs(&doc).unwrap()[0].length, 5);
        let before = doc.clone();
        let mut out = super::super::Fragment::default();
        out.push("new\n", None);
        out.append(&super::super::Fragment::from_row(&doc).unwrap());
        out.write(&mut doc);
        assert_eq!(
            &doc["richBlocks"].as_array().unwrap()[1..],
            before["richBlocks"].as_array().unwrap()
        );
        assert_eq!(doc["embeds"][0]["offset"], 11);
        runs(&doc).unwrap();
        let mut invalid = doc.clone();
        invalid["richBlocks"][1]["id"] = invalid["richBlocks"][0]["id"].clone();
        assert!(runs(&invalid).is_err());
        invalid = doc.clone();
        invalid["richBlocks"][1]["marks"][0]["length"] = json!(4);
        assert!(runs(&invalid).is_err());
        invalid = doc.clone();
        invalid["richBlocks"][3]["objects"][0]["offset"] = json!(1);
        assert!(runs(&invalid).is_err());
        invalid = doc.clone();
        invalid["richRuns"] = json!([]);
        assert!(runs(&invalid).is_err());
        assert!(runs(&json!({"richVersion":1,"body":"","richRuns":[]})).is_err());
    }
}
