//! Lower native command arguments to UniFFI types. Only heterogeneous documents
//! and nested Codable payloads cross as JSON bytes. The Rust decoder validates
//! them against the command schema before dispatch.
use std::{env, fmt::Write, fs, path::PathBuf};

fn camel(s: &str) -> String {
    let mut parts = s.split('_');
    let mut out = parts.next().unwrap().to_owned();
    for part in parts {
        let mut chars = part.chars();
        out.extend(chars.next().unwrap().to_uppercase());
        out.extend(chars);
    }
    out
}

fn main() {
    let mut variants = String::new();
    let mut arms = String::new();
    for cmd in haru_api::native_commands() {
        let variant = cmd.variant;
        let mut fields = Vec::new();
        let mut names = Vec::new();
        let mut inserts = String::new();
        for &(field, ty) in cmd.fields {
            let compact = ty.replace(' ', "");
            let optional = compact.starts_with("Option<");
            let inner = if optional {
                &compact[7..compact.len() - 1]
            } else {
                &compact
            };
            let name = field
                .replace("IDs", "_ids")
                .replace("ID", "_id")
                .replace("parseZone", "parse_zone")
                .replace("taskDate", "task_date");
            let key = camel(field);
            let native = match inner {
                "String" | "u8" | "u32" | "f64" | "bool" | "i64" | "Vec<String>" | "Vec<f64>"
                | "Vec<u32>" => inner,
                "Media" | "BTreeMap<String,String>" => "std::collections::HashMap<String,String>",
                "Vec<Domain>" | "Vec<graph::Relation>" => "Vec<String>",
                "Organization" | "TaskChangeKind" | "RestructureKind" | "graph::Projection"
                | "graph::Direction" | "graph::Flow" | "input::Surface" => "String",
                "Map"
                | "Vec<Map>"
                | "Value"
                | "Box<Fields>"
                | "Vec<input::Candidate>"
                | "Vec<Target>" => "Vec<u8>",
                _ => panic!("Choose a native representation for {variant}.{field}: {inner}"),
            };
            let value = if native == "Vec<u8>" {
                format!("serde_json::from_slice(&{name})?")
            } else {
                format!("serde_json::to_value({name})?")
            };
            let insert = format!("args.insert({key:?}.into(),{value});");
            if optional {
                fields.push(format!("{name}: Option<{native}>"));
                writeln!(inserts, "if let Some({name})={name} {{ {insert} }}").unwrap();
            } else {
                fields.push(format!("{name}: {native}"));
                writeln!(inserts, "{insert}").unwrap();
            }
            names.push(name);
        }
        let (decl, pattern) = if fields.is_empty() {
            (String::new(), String::new())
        } else {
            (
                format!("{{ {} }}", fields.join(",")),
                format!("{{ {} }}", names.join(",")),
            )
        };
        writeln!(variants, "{variant}{decl},").unwrap();
        writeln!(
            arms,
            "Self::{variant}{pattern} => {{ {inserts} {:?} }},",
            cmd.action
        )
        .unwrap();
    }
    let code = format!(
        r#"
        #[derive(uniffi::Enum)]
        pub enum HaruOperation {{ {variants} }}
        impl HaruOperation {{
            fn arguments(self) -> haru_model::Result<serde_json::Map<String,serde_json::Value>> {{
                let mut args=serde_json::Map::new();
                let action=match self {{ {arms} }};
                args.insert("action".into(),action.into());
                Ok(args)
            }}
        }}
    "#
    );
    fs::write(
        PathBuf::from(env::var_os("OUT_DIR").unwrap()).join("operations.rs"),
        code,
    )
    .unwrap();
}
