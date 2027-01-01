//! Shared wire contract. Storage paths, keys and authority are never command arguments.
mod error;
pub use error::Error;
pub mod graph;
pub mod input;
pub mod links;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;
pub fn decode_value<T: serde::de::DeserializeOwned>(value: Value) -> serde_json::Result<T> {
    serde_path_to_error::deserialize(value).map_err(serde::de::Error::custom)
}

pub fn decode_json<T: serde::de::DeserializeOwned>(text: &str) -> serde_json::Result<T> {
    let mut decoder = serde_json::Deserializer::from_str(text);
    let value = serde_path_to_error::deserialize(&mut decoder)
        .map_err(<serde_json::Error as serde::de::Error>::custom)?;
    decoder.end()?;
    Ok(value)
}

type Map = BTreeMap<String, Value>;
type Media = BTreeMap<String, String>;
// Preserve the difference between an omitted field and a request to clear one.
fn present<'de, D: serde::Deserializer<'de>, T: Deserialize<'de>>(
    d: D,
) -> Result<Option<T>, D::Error> {
    T::deserialize(d).map(Some)
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[cfg_attr(feature = "schema", derive(schemars::JsonSchema))]
#[serde(untagged)]
pub enum DateInput {
    Reference(f64),
    Calendar(String),
}

macro_rules! patch {
    ($($key:ident:$ty:ty),* $(,)?)=>{
        #[derive(Debug,Default,Clone,Serialize,Deserialize)]
        #[cfg_attr(feature="schema",derive(schemars::JsonSchema))]
        #[serde(deny_unknown_fields)]
        #[allow(non_snake_case)]
        pub struct Fields {
            $(#[serde(default,deserialize_with="present",skip_serializing_if="Option::is_none")]
              pub $key:Option<Option<$ty>>),*
        }
    }
}
patch! {
    title:String, body:String, collectionID:String, tagIDs:Vec<String>, pinned:bool,
    archived:bool, aliases:Vec<String>, properties:Vec<Map>, manualRank:u64, board:Map,
    date:DateInput, activities:Vec<String>, mood:String, place:String, favorite:bool,
    taskDate:Map, estimate:u32, planned:DateInput, start:DateInput, priority:u8, duration:u32, parentID:String,
    reminder:DateInput, alertMinutes:Vec<u32>, tracking:String, placeAlert:Map, waiting:bool, someday:bool, todayRank:i64, listRank:i64,
    section:String, effort:u8, position:u64, milestone:bool, milestoneID:String,
    autoFinish:bool, dependencies:Vec<String>, recurrence:Map,
    name:String, removed:bool, filter:Map, planning:Map, sequential:bool,
    exclusiveChildren:bool, retired:bool, mergedInto:String, color:String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "schema", derive(schemars::JsonSchema))]
pub enum Domain {
    Notes,
    Tasks,
    Journal,
}
impl Domain {
    pub const ALL: [Self; 3] = [Self::Notes, Self::Tasks, Self::Journal];
    pub fn parse(s: &str) -> Result<Self, Error> {
        Self::ALL
            .into_iter()
            .find(|d| d.name() == s)
            .ok_or_else(|| "Unsupported domain".into())
    }
    pub fn name(self) -> &'static str {
        match self {
            Self::Tasks => "Tasks",
            Self::Notes => "Notes",
            Self::Journal => "Journal",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Access {
    Read,
    Write,
    Destructive,
    Internal,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Grant {
    pub domain: Domain,
    pub access: Access,
    pub collection: Option<String>,
    pub actor: String,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[cfg_attr(feature = "schema", derive(schemars::JsonSchema))]
#[serde(deny_unknown_fields)]
pub struct Target {
    pub id: String,
    pub revision: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[cfg_attr(feature = "schema", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub enum TaskChangeKind {
    #[serde(rename = "githubState")]
    GitHubState,
    Stage,
    Priority,
    Deadline,
    Parent,
    Milestone,
    Require,
    Release,
    Focus,
    Stop,
    Snooze,
    Toggle,
    Complete,
    CompleteAll,
    Reopen,
    Skip,
    Schedule,
    Dependencies,
    Position,
    ImportBlock,
    BoardRank,
    Rank,
    Cancel,
    Restore,
    Trash,
    TrashDetachingChildren,
    Project,
    Repeat,
    Move,
    Pin,
    Unpin,
    Subscribe,
    Unsubscribe,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[cfg_attr(feature = "schema", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub enum Organization {
    Trash,
    Restore,
    Purge,
    TrashCollection,
    RestoreCollection,
    PurgeCollection,
    ArchiveCollection,
    UnarchiveCollection,
    MoveCollection,
    ReorderCollections,
    TrackHabit,
    ResumeTask,
    Link,
    Unlink,
    Move,
    Tag,
    Untag,
    Reflect,
    Archive,
    Unarchive,
    Manual,
    Metadata,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[cfg_attr(feature = "schema", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub enum RestructureKind {
    Promote,
    CopyTree,
    Checklist,
    Merge,
}

#[derive(Debug, Clone, Copy)]
pub struct Spec {
    pub action: &'static str,
    pub description: &'static str,
    pub access: Access,
    pub domains: &'static [Domain],
    pub scoped: bool,
    #[cfg(feature = "schema")]
    pub schema: fn() -> Value,
}
impl Fields {
    pub fn accepts(d: Domain, kind: Option<&str>, key: &str) -> bool {
        if let Some(kind) = kind {
            matches!(key, "name" | "parentID" | "body" | "removed" | "filter")
                || (kind == "tag" && key == "color")
                || (d == Domain::Tasks
                    && kind == "tag"
                    && matches!(key, "exclusiveChildren" | "retired" | "mergedInto"))
                || (d == Domain::Tasks
                    && kind == "project"
                    && matches!(
                        key,
                        "planning"
                            | "sequential"
                            | "recurrence"
                            | "icon"
                            | "color"
                            | "position"
                            | "archived"
                    ))
        } else {
            matches!(key, "body" | "collectionID" | "tagIDs")
                || (d != Domain::Journal && matches!(key, "title" | "pinned"))
                || match d {
                    Domain::Journal => {
                        matches!(
                            key,
                            "date" | "tracking" | "activities" | "place" | "mood" | "favorite"
                        )
                    }
                    Domain::Notes => {
                        matches!(
                            key,
                            "archived" | "aliases" | "properties" | "manualRank" | "board"
                        )
                    }
                    Domain::Tasks => matches!(
                        key,
                        "date"
                            | "taskDate"
                            | "estimate"
                            | "planned"
                            | "start"
                            | "priority"
                            | "duration"
                            | "parentID"
                            | "reminder"
                            | "alertMinutes"
                            | "placeAlert"
                            | "waiting"
                            | "someday"
                            | "todayRank"
                            | "listRank"
                            | "section"
                            | "effort"
                            | "position"
                            | "milestone"
                            | "milestoneID"
                            | "autoFinish"
                            | "dependencies"
                            | "recurrence"
                    ),
                }
        }
    }
}
impl Spec {
    #[cfg(feature = "schema")]
    pub fn input_schema(self, d: Domain, access: Access) -> Value {
        let mut schema = (self.schema)();
        if self.action == "graph" {
            schema["properties"]["depth"]["maximum"] = graph::MAX_DEPTH.into();
            if d != Domain::Tasks {
                if let Some(modes) = schema
                    .pointer_mut("/properties/projection/enum")
                    .and_then(Value::as_array_mut)
                {
                    modes.retain(|mode| mode != "dependencies");
                }
            }
        }
        if let Some(props) = schema
            .pointer_mut("/properties/fields/properties")
            .and_then(Value::as_object_mut)
        {
            props.retain(|k, _| {
                if access < Access::Destructive && matches!(k.as_str(), "mergedInto" | "removed") {
                    return false;
                }
                (self.action != "group" && Fields::accepts(d, None, k))
                    || (self.action != "create"
                        && ["project", "tag", "search"]
                            .iter()
                            .any(|kind| Fields::accepts(d, Some(kind), k)))
            });
        }
        if self.action == "create" && d == Domain::Journal {
            schema["properties"]
                .as_object_mut()
                .unwrap()
                .remove("title");
        }
        if let Some(values) = schema
            .pointer_mut("/properties/command/enum")
            .and_then(Value::as_array_mut)
        {
            values.retain(|x| match x.as_str() {
                Some("trash" | "purge" | "trashCollection" | "purgeCollection" | "merge") => {
                    access >= Access::Destructive
                }
                Some("reflect") => d == Domain::Journal,
                Some("archive" | "unarchive" | "metadata" | "manual") => d == Domain::Notes,
                Some(
                    "archiveCollection"
                    | "unarchiveCollection"
                    | "moveCollection"
                    | "reorderCollections"
                    | "trackHabit"
                    | "resumeTask",
                ) => d == Domain::Tasks,
                _ => true,
            });
        }
        schema
    }

    pub fn platform(self) -> bool {
        matches!(self.action, "ocr" | "calendarEvents" | "publishBlock")
    }
    pub fn allowed(self, grant: &Grant) -> bool {
        self.access != Access::Internal
            && self.access <= grant.access
            && self.domains.contains(&grant.domain)
            && (self.scoped || grant.collection.is_none())
    }
    pub fn tool(self, d: Domain) -> String {
        let mut name = format!("{}_", d.name().to_ascii_lowercase());
        for c in self.action.chars() {
            if c.is_ascii_uppercase() {
                name.push('_')
            }
            name.push(c.to_ascii_lowercase());
        }
        name
    }
}
use Domain::*;
const ALL: &[Domain] = &Domain::ALL;
const N: &[Domain] = &[Notes];
const T: &[Domain] = &[Tasks];
const J: &[Domain] = &[Journal];
const CAL: &[Domain] = &[Tasks, Journal];
const PRIVATE: &[Domain] = &[];
// Each declaration produces a strict argument type, a dispatch variant and a
// discovery entry. There is no second MCP schema or CLI allowlist.
pub struct NativeCommand {
    pub variant: &'static str,
    pub action: &'static str,
    pub fields: &'static [(&'static str, &'static str)],
}
macro_rules! commands {
    ($( $variant:ident $name:literal $apps:ident $access:ident $scope:literal
      $doc:literal {$( $field:ident : $ty:ty ),*} )*) => {
        $(#[derive(Debug,Clone,Serialize,Deserialize)]
        #[cfg_attr(feature="schema",derive(schemars::JsonSchema))]
        #[serde(deny_unknown_fields,rename_all="camelCase")]
        #[allow(non_snake_case)]
        pub struct $variant {$(pub $field:$ty),*})*
        #[derive(Debug,Clone,Serialize,Deserialize)]
        #[serde(tag="action")]
        pub enum Command { $(#[serde(rename=$name)] $variant($variant)),* }
        /// Generate the native operation enum from the same field list as serde.
        pub fn native_commands() -> impl Iterator<Item = NativeCommand> {
            [$(NativeCommand { variant:stringify!($variant), action:$name,
                fields:&[$((stringify!($field),stringify!($ty))),*] }),*].into_iter()
        }
        pub static SPECS:&[Spec]=&[$(Spec{action:$name,description:$doc,access:Access::$access,
             domains:$apps,scoped:$scope,
             #[cfg(feature="schema")]
             schema:|| {
                 let mut settings=schemars::generate::SchemaSettings::draft2020_12();
                 settings.inline_subschemas=true;
                 let mut schema=serde_json::to_value(settings.into_generator().into_root_schema_for::<$variant>()).unwrap();
                 let map=schema.as_object_mut().unwrap();
                 map.remove("$schema"); map.remove("title");
                 map.entry("properties").or_insert_with(||serde_json::json!({}));
                 schema
             }
        }),*];
        impl Command {
            fn decode_fields(action:&str, args:Value)->serde_json::Result<Self> {
                match action {
                    $($name => decode_value(args).map(Self::$variant),)*
                    _ => Err(serde::de::Error::custom("Unknown action")),
                }
            }
            pub fn action(&self)->&'static str { match self {$(Self::$variant(_)=>$name),*} }
            pub fn spec(&self)->Spec { *SPECS.iter().find(|s|s.action==self.action()).unwrap() }
        }
    }
}
commands! {
    Graph "graph" ALL Read false "Explore dependencies, backlinks or all relations. Focus by local ID. Depth 0–12. Blocks arrows run from prerequisite to dependent. Returns ready tasks, execution order, conflicts and estimated critical path when complete." {projection:Option<graph::Projection>,focus:Option<String>,depth:Option<u8>,direction:Option<graph::Direction>,flow:Option<graph::Flow>,hide_completed:Option<bool>,projectID:Option<String>,ids:Option<Vec<String>>,relations:Option<Vec<graph::Relation>>,domains:Option<Vec<Domain>>}
    List "list" ALL Read true "List items in native order. Tasks views include Today, Upcoming, Waiting, Done and Inbox. Dates use YYYY-MM-DD or today." {include_closed:Option<bool>,view:Option<String>, date:Option<String>, filter:Option<Map>, sort:Option<String>, limit:Option<u32>, offset:Option<u32>}
    DailySummary "dailySummary" ALL Read true "Day activity with IDs and counts. Includes modified items and task completions." {date:Option<String>}
    AppendDay "appendDay" J Write true "Append to a single entry on a day, creating an entry if absent. Multiple matches require an explicit ID." {date:Option<String>,body:String}
    Get "get" ALL Read true "Fetch a full item or collection by id. Tasks also accept short references such as HR-104." {id:String}
    Create "create" ALL Write true "Create an item. Optional fields include collectionID, tagIDs, taskDate, estimate, priority, mood, favorite and aliases as applicable. Times are Apple reference seconds or ISO dates." {title:Option<String>,body:Option<String>,fields:Option<Box<Fields>>,media:Option<Media>}
    Update "update" ALL Write true "Patch an item or group at its observed revision. Null removes optional fields." {id:String,revision:i64,fields:Box<Fields>,media:Option<Media>}
    Append "append" ALL Write true "Append text to a specific revision." {id:String,revision:i64,body:String}
    Group "group" ALL Write false "Create a folder, project, area, journal, tag, template or saved search." {kind:String,name:String,fields:Option<Box<Fields>>}
    Complete "complete" T Write true "Complete the observed task occurrence by UUID or short reference (HR-104). Never reopens a completed task." {id:String,revision:i64}
    Audit "audit" ALL Read false "Recent external writes, with actor, operation and committed revisions." {limit:Option<u32>}
    Generation "generation" ALL Read false "Local change counter for subscriptions." {}
    DocumentRecovery "documentRecovery" PRIVATE Internal false "Review or retry quarantined documents." {command:String,ticket:Option<i64>}
    LibraryStatus "libraryStatus" ALL Read false "Check integrity and pending replication." {}
    Recognized "recognized" ALL Read false "Read local attachment recognition text." {name:String}
    Recognize "recognize" ALL Write false "Index attachment text locally." {name:String,data:String}
    FileKey "fileKey" ALL Read false "Compute an attachment key from base64 data." {payload:String}
    File "file" ALL Read false "Fetch attachment bytes as base64." {name:String}
    Backup "backup" ALL Read false "Export a restorable archive with groups, items and media." {}
    Versions "versions" ALL Read false "List historical revisions." {id:String}
    PreviewVersion "previewVersion" ALL Read false "Preview title and body at a historical version." {id:String,revision:i64,version:i64}
    RestoreVersion "restoreVersion" ALL Destructive false "Restore title and body as a new revision." {id:String,revision:i64,version:i64}
    Markdown "markdown" ALL Read false "Export selected revisions as Markdown pages with media." {targets:Vec<Target>}
    CaptureDraft "captureDraft" PRIVATE Internal false "Local capture queue" {command:String,name:String,id:Option<String>,revision:Option<i64>,data:Option<String>}
    CapturePlan "capturePlan" ALL Read true "Suggest a destination locally without changing text" {locale:Option<String>,body:String,zone:Option<String>}
    QuickAdd "quickAdd" ALL Write false "Create or append once with a stable request UUID and optional source and files. For a single new task pass parseZone (IANA) to interpret the first line." {locale:Option<String>,requestID:String,body:String,parseZone:Option<String>,batch:Option<bool>,prepend:Option<bool>,title:Option<String>,url:Option<String>,id:Option<String>,revision:Option<i64>,media:Option<Media>,priority:Option<u8>,planned:Option<f64>,taskDate:Option<Map>,estimate:Option<u32>,tagIDs:Option<Vec<String>>,collectionID:Option<String>}
    Capture "capture" ALL Write false "Import text, HTML or third-party sources. data is a JSON array encoded as a string." {data:String,names:Option<Vec<String>>,media:Option<Media>,id:Option<String>,revision:Option<i64>}
    ExportGroups "exportGroups" ALL Read false "Export selected items' organizational ancestors." {names:Vec<String>}
    ExportFiles "exportFiles" ALL Read false "Export files referenced by Markdown bodies." {bodies:Vec<String>}
    Filter "filter" ALL Read true "Return matching item IDs using native search filters." {filter:Map}
    Search "search" ALL Read true "Full text search for data. Returns matching items." {data:String}
    Load "load" ALL Read false "Load the complete catalog or check for changes since version." {version:Option<i64>}
    Previews "previews" T Read false "Preview tasks linked to a source reference." {version:Option<i64>,source:Map,day_start:Option<f64>,day_end:Option<f64>}
    JournalReview "journalReview" J Read false "Review entries by successive local midnight boundaries, mood, activity or place." {boundaries:Vec<f64>,name:Option<String>,mood:Option<String>,activity:Option<String>,place:Option<String>}
    Review "review" T Read false "Task progress, dependencies, timeline and focus for an interval." {day_start:f64,day_end:f64,names:Option<Vec<String>>,boundaries:Option<Vec<f64>>}
    Ocr "ocr" ALL Write false "Recognize and index an attachment using Vision or PDFKit in the signed app." {name:String}
    CalendarEvents "calendarEvents" CAL Read false "List local Apple Calendar events for a day with separate user confirmation." {date:String}
    PublishBlock "publishBlock" T Write false "Add an Apple Calendar block with user confirmation. Uses the default calendar if destination is absent." {id:String,revision:i64,day_start:f64,minutes:Option<u32>,destination:Option<String>}
    CalendarBlock "calendarBlock" T Read true "Prepare a calendar block for a task without publishing." {id:String,revision:i64,day_start:f64,minutes:Option<u32>}
    Restructure "restructure" T Write false "Promote, copy a tree, make a checklist or mark a duplicate." {id:String,revision:i64,command:RestructureKind,destination:Option<String>,target_revision:Option<i64>}
    Project "project" T Write false "Advance or duplicate a project, save a task or project template, or instantiate a template." {projectID:String,revision:i64,command:String,name:Option<String>,destination:Option<String>,copies:Option<BTreeMap<String,String>>}
    Organize "organize" ALL Write true "Apply one organization command. name is a tag or collection ID. For link, reflect or metadata, data is a JSON string." {targets:Vec<Target>,command:Organization,name:Option<String>,data:Option<String>}
    ReverseSelection "reverseSelection" ALL Destructive false "Undo a batch using its returned name token as data. Returns the redo token." {data:String,names:Option<Vec<String>>}
    Extract "extract" N Write false "Extract a UTF-16 range into a linked note." {id:String,revision:i64,location:u32,length:u32,destination:Option<String>}
    Related "related" N Read false "Find incoming and outgoing note references, mentions and duplicates." {id:String}
    TaskChange "taskChange" T Write true "Apply a task command atomically to all targets. value carries its date, priority, recurrence, stage or dependencies." {targets:Vec<Target>,command:TaskChangeKind,value:Option<Value>}
    CreateTasks "createTasks" T Write false "Create a batch of tasks. data is a JSON array of task records encoded as a string." {data:String,requestID:Option<String>}
    Duplicate "duplicate" T Write false "Duplicate a task at revision. Optional data is the new UUID." {id:String,revision:i64,data:Option<String>}
    ImportArchive "importArchive" ALL Destructive false "Restore a Haru archive encoded as a JSON string into local storage." {data:String}
    Toggle "toggle" T Write false "Toggle an inline task linked to a source." {id:String,revision:i64,source:Map,day_start:Option<f64>,day_end:Option<f64>}
    MigrationPlan "migrationPlan" ALL Read false "Plan media needed by the capture importer." {data:String,names:Vec<String>}
    Fold "fold" ALL Read true "Compute fold at UTF-16 caret." {body:String,caret:u32}
    NoteOrder "noteOrder" N Read true "Order supplied notes." {rows:Vec<Map>,mode:String}
    Sections "sections" ALL Read true "Compute heading sections." {body:String}
    Occurrence "occurrence" ALL Read true "Find next or previous occurrence." {body:String,query:String,cursor:Option<u32>,backward:Option<bool>}
    Statistics "statistics" ALL Read true "Count writing statistics." {body:String}
    EditText "editText" ALL Read true "Apply an editor command to supplied text, using UTF-16 offsets." {body:String,command:String,location:u32,length:Option<u32>,label:Option<String>,target:Option<String>}
    Decorations "decorations" ALL Read true "Parse inline markup." {body:String}
    Input "input" ALL Read true "Preview text with UTF-16 caret and optional candidates. No writes. Zone is an IANA name." {locale:Option<String>,body:String,surface:input::Surface,caret:Option<u32>,marked:Option<bool>,zone:Option<String>,candidates:Option<Vec<input::Candidate>>,dismissed:Option<Vec<u32>>}
    CapturePreview "capturePreview" T Read false "Resolve a task against local projects and tags without writing. Pass an IANA time zone." {locale:Option<String>,body:String,zone:String,dismissed:Option<Vec<u32>>}
    CaptureTask "captureTask" T Write false "Capture a single task with recognized metadata. Preview first. Dismiss by UTF-16 start offset." {locale:Option<String>,body:String,zone:String,dismissed:Option<Vec<u32>>}
    SpokenTasks "spokenTasks" T Read true "Split spoken actions for review." {body:String}
    FocusPhases "focusPhases" T Read true "Plan four focus intervals and breaks." {start:f64,minutes:u32}
    Tracking "tracking" ALL Read true "Review supplied check-ins and milestones on a local calendar day." {rows:Vec<Map>,today:String}
    ImportTickTick "importTickTick" T Write false "Import a reviewed TickTick CSV as a single transaction." {body:String,parse_zone:String}
    TickTick "tickTick" T Read true "Preview TickTick backup CSV without writing." {body:String,zone:String}
    CaptureTitles "captureTitles" T Read true "Parse task titles from pasted lines." {body:String}
    Outline "outline" ALL Read true "Build the document outline." {body:String}
    Schedule "schedule" T Read true "Plan supplied tasks. Optional availability {start, end, zone, busy: [{start,end}]} returns suggestedDates keyed by task ID for unscheduled, unblocked work in list order. Use Apple reference seconds and an IANA zone. Suggestions do not edit tasks." {rows:Vec<Map>,scope:String,day_end:f64,sequential:Option<Vec<String>>,rule:Option<Map>,dates:Option<Map>,workflows:Option<Map>,deadline_ends:Option<Map>,sort:Option<String>,include_closed:Option<bool>,availability:Option<Map>}
    ShiftList "shiftList" ALL Read true "Indent or outdent a list." {body:String,line:u32,inward:bool}
    NormalizeLists "normalizeLists" ALL Read true "Normalize list numbering." {before:String,body:String}
    ListMarker "listMarker" ALL Read true "Parse a list marker." {line:String}
    Save "save" PRIVATE Internal false "Native document commit" {data:String,media:Option<Media>}
    CanvasDocument "canvasDocument" PRIVATE Internal false "Validate and order a versioned canvas" {data:String}
    EditBoard "editBoard" PRIVATE Internal false "Commit a revision-checked Notes board edit" {id:String,revision:i64,changes:Map,media:Option<Media>}
    SaveProperties "saveProperties" PRIVATE Internal false "Native property commit" {data:String,media:Option<Media>}
    PasteHtml "pasteHtml" PRIVATE Internal false "Convert a native clipboard fragment without fetching resources" {body:String}
    LocalSchedule "localSchedule" PRIVATE Internal false "Project a committed task catalog at one exact generation" {version:i64,data:String}
    LoadChanges "loadChanges" PRIVATE Internal false "Refresh a device catalog incrementally" {version:i64}
    CalendarLinks "calendarLinks" PRIVATE Internal false "Device-local EventKit link review" {command:String,id:Option<String>,name:Option<String>,data:Option<String>,revision:Option<i64>}
    MigrationSnapshot "migrationSnapshot" PRIVATE Internal false "Native migration" {data:String}
    SyncBind "syncBind" PRIVATE Internal false "CloudKit" {account:String}
    SyncPending "syncPending" PRIVATE Internal false "CloudKit" {account:String}
    SyncState "syncState" PRIVATE Internal false "CloudKit" {account:String,state:String}
    SyncImport "syncImport" PRIVATE Internal false "CloudKit" {account:String,name:String,payload:String}
    SyncAck "syncAck" PRIVATE Internal false "CloudKit" {account:String,names:Vec<String>}
}
impl Command {
    pub fn parse(action: &str, args: Value) -> serde_json::Result<Self> {
        let obj = serde_json::from_value::<Map>(args)?;
        if obj.contains_key("action") {
            return Err(serde::de::Error::custom("Reserved argument: action"));
        }
        Self::decode_fields(action, Value::Object(obj.into_iter().collect()))
    }
    pub fn required(&self) -> Access {
        match self {
            Self::Group(q)
                if q.fields
                    .as_ref()
                    .is_some_and(|f| f.mergedInto.is_some() || f.removed == Some(Some(true))) =>
            {
                Access::Destructive
            }
            Self::Restructure(r) if r.command == RestructureKind::Merge => Access::Destructive,
            Self::Update(u)
                if u.fields.removed == Some(Some(true)) || u.fields.mergedInto.is_some() =>
            {
                Access::Destructive
            }
            Self::Organize(Organize {
                command:
                    Organization::Trash
                    | Organization::Purge
                    | Organization::TrashCollection
                    | Organization::PurgeCollection,
                ..
            })
            | Self::TaskChange(TaskChange {
                command: TaskChangeKind::Trash | TaskChangeKind::TrashDetachingChildren,
                ..
            }) => Access::Destructive,
            _ => self.spec().access,
        }
    }
}

#[test]
fn command_error_identifies_index() {
    let err = Command::parse("graph", serde_json::json!({"ids":["a",false]})).unwrap_err();
    assert!(err.to_string().contains("ids[1]"));
    assert!(decode_json::<Value>("{} {}").is_err());
}
