mod backend;
use clap::Parser;
use haru_api::{Access, Command, Domain, Grant, SPECS};
use haru_model::Result;
use serde_json::{json, Value};
use std::{
    fs::OpenOptions,
    io::{Read, Write},
    os::unix::fs::OpenOptionsExt,
    path::PathBuf,
};

#[derive(Parser)]
#[command(
    version,
    about = "Haru local automation",
    after_help = "Examples:
  haru notes create --title Ideas --body 'A sketch'
  haru tasks list --view today
  haru tasks complete ID --revision 1
  haru --grant journal:read journal entries --date today
  haru --grant notes:read --grant tasks:write mcp
  haru schema tasks taskChange
  haru tasks taskChange --input -  # typed JSON arguments on stdin
  haru search release --all
  haru export --all --output ./backup"
)]
struct Args {
    /// notes, tasks, journal, schema, search, summary, export or mcp
    app: String,
    /// Action from 'haru schema', or a query for suite search
    action: Option<String>,
    /// ID, query or title, followed by optional append text
    args: Vec<String>,
    /// Standalone library root. Never use this for signed App Group storage.
    #[arg(long, conflicts_with = "apps")]
    root: Option<PathBuf>,
    /// Directory of signed .app bundles (default /Applications)
    #[arg(long)]
    apps: Option<PathBuf>,
    /// APP:read|write|destructive[:group:UUID]. Repeat for different apps.
    #[arg(long)]
    grant: Vec<String>,
    /// Label for the local audit trail
    #[arg(long)]
    actor: Option<String>,
    /// JSON arguments, @file or - for stdin
    #[arg(long)]
    input: Option<String>,
    #[arg(long)]
    revision: Option<i64>,
    #[arg(long)]
    title: Option<String>,
    #[arg(long)]
    body: Option<String>,
    #[arg(long)]
    stdin: bool,
    #[arg(long)]
    view: Option<String>,
    #[arg(long)]
    date: Option<String>,
    /// Due day or RFC 3339 instant for a task
    #[arg(long, alias = "planned")]
    due: Option<String>,
    #[arg(long)]
    fields: Option<String>,
    #[arg(long)]
    limit: Option<u32>,
    #[arg(long)]
    offset: Option<u32>,
    #[arg(long)]
    all: bool,
    /// Compact JSON, suitable for scripts
    #[arg(long)]
    json: bool,
    #[arg(long,value_parser=["json","markdown"])]
    format: Option<String>,
    /// Write to a new file. Suite exports use a new directory.
    #[arg(long)]
    output: Option<PathBuf>,
}
fn domain(name: &str) -> Result<Domain> {
    Domain::ALL
        .into_iter()
        .find(|d| d.name().eq_ignore_ascii_case(name))
        .ok_or_else(|| "Choose notes, tasks or journal".into())
}
fn grants(a: &Args) -> Result<Vec<Grant>> {
    let actor = format!(
        "{}:{}",
        if a.app == "mcp" { "mcp" } else { "cli" },
        a.actor.as_deref().unwrap_or("local")
    );
    if actor.len() > 96 || actor.chars().any(char::is_control) {
        return Err("Invalid actor".into());
    }
    let mut out = vec![];
    for s in &a.grant {
        let mut parts = s.splitn(3, ':');
        let d = domain(parts.next().unwrap())?;
        if out.iter().any(|g: &Grant| g.domain == d) {
            return Err("Specify one grant per app".into());
        }
        let access = match parts.next() {
            Some("read") => Access::Read,
            Some("write") => Access::Write,
            Some("destructive") => Access::Destructive,
            _ => return Err("Expected read, write or destructive".into()),
        };
        let collection = parts.next().map(str::to_owned);
        if collection.as_ref().is_some_and(|s| {
            !s.starts_with("group:") || s.len() > 128 || s.chars().any(char::is_control)
        }) {
            return Err("Invalid collection ID".into());
        }
        out.push(Grant {
            domain: d,
            access,
            collection,
            actor: actor.clone(),
        });
    }
    if out.is_empty() {
        if a.app == "mcp" {
            return Err("MCP requires explicit --grant APP:ACCESS".into());
        }
        let op = a.action.as_deref().unwrap_or_default();
        let read = matches!(a.app.as_str(), "search" | "summary" | "export")
            || matches!(op, "export" | "history" | "watch")
            || SPECS
                .iter()
                .any(|s| s.action == op && s.access == Access::Read);
        for d in [Domain::Notes, Domain::Tasks] {
            out.push(Grant {
                domain: d,
                access: if read { Access::Read } else { Access::Write },
                collection: None,
                actor: actor.clone(),
            })
        }
    }
    Ok(out)
}
fn input(s: &str) -> Result<String> {
    Ok(if s == "-" {
        let mut text = String::new();
        std::io::stdin().read_to_string(&mut text)?;
        text
    } else if let Some(path) = s.strip_prefix('@') {
        std::fs::read_to_string(path)?
    } else {
        s.into()
    })
}
fn write_new(path: &std::path::Path, bytes: &[u8]) -> Result<()> {
    let mut f = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)?;
    f.write_all(bytes)?;
    f.sync_all()?;
    Ok(())
}
fn print_result(a: &Args, v: Value) -> Result<()> {
    let text = if a.format.as_deref() == Some("markdown") {
        v["rows"][0]["text"]
            .as_str()
            .ok_or("No Markdown returned")?
            .to_owned()
    } else if a.json {
        v.to_string()
    } else {
        serde_json::to_string_pretty(&v)?
    };
    if let Some(path) = &a.output {
        write_new(path, text.as_bytes())?
    } else {
        println!("{text}")
    }
    Ok(())
}
fn schema(a: &Args) -> Result<()> {
    let app = a.action.as_deref().map(domain).transpose()?;
    let mut rows = vec![];
    for d in Domain::ALL
        .into_iter()
        .filter(|d| app.is_none_or(|v| v == *d))
    {
        for spec in SPECS.iter().filter(|s| {
            s.domains.contains(&d) && a.args.first().is_none_or(|name| *name == s.action)
        }) {
            rows.push(json!({"app":d,"action":spec.action,"tool":spec.tool(d),"access":spec.access,
              "signedApp":spec.platform(),"collectionScoped":spec.scoped,"description":spec.description,"inputSchema":spec.input_schema(d,Access::Destructive)}));
        }
    }
    if rows.is_empty() {
        return Err("No such operation".into());
    }
    print_result(a, json!(rows))
}
fn main() {
    if std::env::var_os("HARU_TRACE").as_deref() == Some(std::ffi::OsStr::new("1")) {
        use tracing_subscriber::{filter::Targets, fmt::format::FmtSpan};
        let filter = Targets::new().with_target(
            "haru.operations",
            tracing_subscriber::filter::LevelFilter::DEBUG,
        );
        use tracing_subscriber::{prelude::*, Layer};
        let _ = tracing_subscriber::registry()
            .with(
                tracing_subscriber::fmt::layer()
                    .with_writer(std::io::stderr)
                    .with_span_events(FmtSpan::CLOSE)
                    .with_filter(filter),
            )
            .try_init();
    }
    if let Err(e) = run(Args::parse()) {
        eprintln!("{}", json!({"error":e.to_string()}));
        std::process::exit(1)
    }
}
fn run(a: Args) -> Result<()> {
    if a.app == "schema" {
        return schema(&a);
    }
    let grants = grants(&a)?;
    let host = if let Some(root) = &a.root {
        backend::local(root.clone())
    } else {
        backend::signed(a.apps.clone().unwrap_or_else(|| "/Applications".into()))
    };
    if a.app == "mcp" {
        if a.action.is_some() || a.input.is_some() || a.stdin || a.output.is_some() {
            return Err("MCP owns stdin and stdout".into());
        }
        return tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()?
            .block_on(haru_mcp::serve(grants, host, a.root.is_none()))
            .map_err(Into::into);
    }
    if matches!(a.app.as_str(), "search" | "summary" | "export") {
        if !a.all {
            return Err("Use --all to select all granted apps".into());
        }
        let mut result = json!({});
        for g in &grants {
            let c = if a.app == "summary" {
                Command::parse("dailySummary", json!({"date":a.date}))?
            } else if a.app == "search" {
                Command::parse(
                    "search",
                    json!({"data":a.action.as_ref().ok_or("Missing query")?}),
                )?
            } else {
                Command::parse("backup", json!({}))?
            };
            if !c.spec().allowed(g) {
                return Err(haru_model::Error::Denied("Not authorized"));
            }
            result[g.domain.name()] = host(g, &c)?;
        }
        if let Some(path) = a.output.as_ref().filter(|_| a.app == "export") {
            use std::os::unix::fs::DirBuilderExt;
            std::fs::DirBuilder::new().mode(0o700).create(path)?;
            for g in &grants {
                write_new(
                    &path.join(format!("{}.json", g.domain.name())),
                    &serde_json::to_vec(&result[g.domain.name()])?,
                )?
            }
            return Ok(());
        }
        return print_result(&a, result);
    }
    let d = domain(&a.app)?;
    let g = grants
        .iter()
        .find(|g| g.domain == d)
        .ok_or("App not granted. Use --grant APP:read or APP:write.")?;
    let mut op = a
        .action
        .as_deref()
        .ok_or("Missing operation. See haru schema APP.")?;
    if op == "entries" && d == Domain::Journal {
        op = "list"
    }
    if op == "append"
        && d == Domain::Journal
        && a.args.len() == 1
        && !a.stdin
        && a.body.is_none()
        && a.input.is_none()
        && a.revision.is_none()
    {
        op = "appendDay"
    }
    if op == "history" {
        op = "versions"
    }
    if op == "export" {
        op = "backup"
    }
    let mut args = if let Some(s) = &a.input {
        serde_json::from_str::<Value>(&input(s)?)?
    } else {
        json!({})
    };
    if !args.is_object() {
        return Err("Expected JSON argument object".into());
    }
    if let Some(s) = &a.fields {
        args["fields"] = serde_json::from_str(&input(s)?)?
    }
    if !args["fields"].is_null() && !args["fields"].is_object() {
        return Err("Expected a fields object".into());
    }
    if let Some(s) = &a.due {
        if d != Domain::Tasks || !matches!(op, "create" | "update") {
            return Err("--due requires tasks create or update".into());
        }
        args["fields"]["date"] = json!(s);
    }
    if let Some(n) = a.limit {
        args["limit"] = json!(n)
    }
    if let Some(n) = a.offset {
        args["offset"] = json!(n)
    }
    if let Some(n) = a.revision {
        args["revision"] = json!(n)
    }
    if let Some(s) = &a.title {
        args["title"] = json!(s)
    }
    if let Some(s) = &a.view {
        args["view"] = json!(s)
    }
    if let Some(s) = &a.date {
        if matches!(op, "list" | "appendDay" | "dailySummary" | "calendarEvents") {
            args["date"] = json!(s)
        } else if matches!(op, "create" | "update") {
            args["fields"]["date"] = json!(s)
        } else {
            return Err("Unexpected date".into());
        }
    }
    if let Some(s) = &a.body {
        args["body"] = json!(s)
    }
    if a.stdin {
        if a.input.as_deref() == Some("-") || a.fields.as_deref() == Some("-") {
            return Err("Choose one stdin input".into());
        }
        args["body"] = json!(input("-")?);
    }
    if a.args.len() > if op == "append" { 2 } else { 1 } {
        return Err("Too many arguments".into());
    }
    if let Some(first) = a.args.first() {
        let key = match op {
            "appendDay" => "body",
            "search" | "reverseSelection" | "importArchive" => "data",
            "create" if d == Domain::Journal => "body",
            "create" => "title",
            "file" | "recognized" => "name",
            _ => "id",
        };
        args[key] = json!(if op == "importArchive" {
            input(first)?
        } else {
            first.clone()
        });
    }
    if let Some(s) = a.args.get(1) {
        args["body"] = json!(s)
    }
    if op == "update" {
        for k in ["title", "body"] {
            if let Some(x) = args.as_object_mut().unwrap().remove(k) {
                args["fields"][k] = x
            }
        }
    }
    if a.format.as_deref() == Some("markdown") && op != "get" {
        return Err("Use get ID --format markdown".into());
    }
    if op == "watch" {
        let cmd = Command::parse("generation", args)?;
        let mut last = Value::Null;
        loop {
            let next = host(g, &cmd)?;
            if next != last {
                println!("{next}");
                std::io::stdout().flush()?;
                last = next;
            }
            std::thread::sleep(std::time::Duration::from_secs(2))
        }
    }
    if matches!(
        op,
        "append"
            | "complete"
            | "update"
            | "duplicate"
            | "extract"
            | "restoreVersion"
            | "previewVersion"
            | "calendarBlock"
            | "publishBlock"
    ) && args["revision"].is_null()
    {
        let get = Command::parse("get", json!({"id":args["id"]}))?;
        args["revision"] = host(g, &get)?["row"]["revision"].clone()
    }
    let cmd = Command::parse(op, args)?;
    if !cmd.spec().allowed(g) || cmd.required() > g.access {
        return Err(haru_model::Error::Denied("Insufficient grant"));
    }
    let mut result = host(g, &cmd)?;
    if a.format.as_deref() == Some("markdown") {
        let row = &result["row"];
        result = host(
            g,
            &Command::parse(
                "markdown",
                json!({"targets":[{"id":row["id"],"revision":row["revision"]}]}),
            )?,
        )?;
    }
    print_result(&a, result)
}
