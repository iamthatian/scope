uniffi::setup_scaffolding!();

#[uniffi::export]
pub fn haru_command(input: String) -> String {
    haru_core::request(&input)
        .unwrap_or_else(|error| serde_json::json!({"error":error.to_string()}))
        .to_string()
}

/// Keep key material out of the JSON command, debug descriptions and replies.
#[uniffi::export]
pub fn haru_protected_command(input: String, key: Vec<u8>) -> String {
    let key = zeroize::Zeroizing::new(key);
    haru_core::request_with_key(&input, Some(&key))
        .unwrap_or_else(|error| serde_json::json!({"error":error.to_string()}))
        .to_string()
}

/// Signed app host only. Resolve the database and Keychain material inside
/// the owning sandbox. The child cannot direct a command to another domain.
#[uniffi::export]
pub fn haru_automation(
    domain: String,
    path: String,
    index: Option<String>,
    key: Option<Vec<u8>>,
    grant: String,
    command: String,
) -> String {
    let key = key.map(zeroize::Zeroizing::new);
    let perform = || -> Result<serde_json::Value, Box<dyn std::error::Error>> {
        let grant: haru_api::Grant = serde_json::from_str(&grant)?;
        let domain = haru_api::Domain::parse(&domain)?;
        let command: haru_api::Command = serde_json::from_str(&command)?;
        if grant.domain != domain
            || !command.spec().allowed(&grant)
            || command.required() > grant.access
        {
            return Err("Not authorized".into());
        }
        let mut store = match key.as_ref() {
            Some(key) => haru_core::Store::open_encrypted(&path, domain, key)?,
            None => haru_core::Store::open(&path, domain)?,
        };
        use haru_api::{CalendarBlock, Command, File};
        let instruction = match &command {
            Command::Ocr(q) => Some((
                Command::File(File {
                    name: q.name.clone(),
                }),
                "ocr",
            )),
            Command::PublishBlock(q) => Some((
                Command::CalendarBlock(CalendarBlock {
                    id: q.id.clone(),
                    revision: q.revision,
                    day_start: q.day_start,
                    minutes: q.minutes,
                }),
                "publishBlock",
            )),
            Command::CalendarEvents(q) => {
                return Ok(
                    serde_json::json!({"platform":"calendarEvents","date":haru_core::timestamp(&q.date)?}),
                )
            }
            _ => None,
        };
        if let Some((step, platform)) = instruction {
            let result = haru_core::execute(&mut store, &grant, &step, None)?;
            return Ok(serde_json::json!({"platform":platform,"data":result,"args":command}));
        }
        let reply = haru_core::execute(&mut store, &grant, &command, index.as_deref())?;
        Ok(serde_json::json!({"result":reply,"changed":command.required()!=haru_api::Access::Read}))
    };
    perform()
        .unwrap_or_else(|error| serde_json::json!({"error":error.to_string()}))
        .to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    #[test]
    fn encrypted_automation_and_native_clients_share_revisions_and_outbox() {
        for d in haru_api::Domain::ALL {
            let temp =
                std::env::temp_dir().join(format!("haru-ffi-{}-{}", std::process::id(), d.name()));
            std::fs::create_dir(&temp).unwrap();
            let path = temp.join("data.sqlite").to_str().unwrap().to_string();
            let key = vec![23; 32];
            let call = |grant, command: Value| {
                let grant = json!({"domain":grant,"access":"write","actor":"test"});
                serde_json::from_str::<Value>(&haru_automation(
                    d.name().into(),
                    path.clone(),
                    None,
                    Some(key.clone()),
                    grant.to_string(),
                    command.to_string(),
                ))
                .unwrap()
            };
            let mut create = json!({"action":"create","body":"private123"});
            if d != haru_api::Domain::Journal {
                create["title"] = json!("test")
            }
            assert!(call(
                if d == haru_api::Domain::Tasks {
                    haru_api::Domain::Notes
                } else {
                    haru_api::Domain::Tasks
                },
                create.clone()
            )["error"]
                .is_string());
            assert!(!std::path::Path::new(&path).exists());
            let result = call(d, create);
            let row = &result["result"]["row"];
            assert_eq!(row["body"], "private123", "{result}");
            let native = |mut q: Value| {
                q["path"] = json!(path);
                q["domain"] = json!(d);
                serde_json::from_str::<Value>(&haru_protected_command(q.to_string(), key.clone()))
                    .unwrap()
            };
            assert_eq!(native(json!({"action":"load"}))["rows"][0], *row);
            let mut updated = row.clone();
            updated["body"] = json!("native edit");
            updated["revision"] = json!(2);
            assert_eq!(
                native(json!({"action":"save","data":updated.to_string()})),
                json!({"name":null})
            );
            let lookup = call(d, json!({"action":"get","id":row["id"]}));
            assert_eq!(lookup["result"]["row"]["body"], "native edit");
            assert!(call(
                d,
                json!({"action":"append","id":row["id"],"revision":1,"body":"stale"})
            )["error"]
                .is_string());
            assert!(call(d, json!({"action":"syncBind","account":"test"}))["error"].is_string());
            assert!(native(json!({"action":"syncBind","account":"test"}))["error"].is_null());
            assert!(
                !native(json!({"action":"syncPending","account":"test"}))["records"]
                    .as_array()
                    .unwrap()
                    .is_empty()
            );
            let file =
                call(d, json!({"action":"fileKey","payload":"YWJj"}))["result"]["name"].clone();
            let mut media = json!({});
            media[file.as_str().unwrap()] = json!("YWJj");
            let body = format!("[file](haru-file:{})", file.as_str().unwrap());
            assert!(call(d,json!({"action":"update","id":row["id"],"revision":2,"fields":{"body":body},"media":media}))["error"].is_null());
            assert_eq!(
                call(d, json!({"action":"ocr","name":file}))["data"]["payload"],
                "YWJj"
            );
            if d != haru_api::Domain::Notes {
                assert_eq!(
                    call(d, json!({"action":"calendarEvents","date":"today"}))["platform"],
                    "calendarEvents"
                );
            }
            if d == haru_api::Domain::Tasks {
                let block = call(
                    d,
                    json!({"action":"publishBlock","id":row["id"],"revision":3,"dayStart":500}),
                );
                assert_eq!(block["data"]["rows"][0]["title"], "test");
            }
            std::fs::remove_dir_all(temp).unwrap();
        }
    }
}

#[uniffi::export]
#[allow(clippy::too_many_arguments)]
pub fn haru_envelope(
    seal: bool,
    domain: String,
    purpose: String,
    library: Vec<u8>,
    epoch: u64,
    name: String,
    key: Vec<u8>,
    bytes: Vec<u8>,
) -> Option<Vec<u8>> {
    let key = zeroize::Zeroizing::new(key);
    let bytes = zeroize::Zeroizing::new(bytes);
    let scope = haru_crypto::Scope {
        domain: &domain,
        purpose: &purpose,
        library: &library,
        epoch,
        name: &name,
    };
    if seal {
        scope.seal(&key, &bytes)
    } else {
        scope.open(&key, &bytes)
    }
}
#[uniffi::export]
pub fn haru_policy(current: String, previous: String, write: bool) -> bool {
    haru_crypto::policy::check(&current, &previous, write)
}

#[uniffi::export]
pub fn haru_register_index(path: String, key: Vec<u8>) -> bool {
    haru_core::Store::register_index(path, key)
}

#[uniffi::export]
pub fn haru_advance_policy(
    current: String,
    rotate: bool,
    removed: bool,
    verified: bool,
    close: bool,
) -> Option<String> {
    haru_crypto::policy::advance(&current, rotate, removed, verified, close)
}
