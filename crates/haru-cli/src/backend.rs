use haru_api::{Access, Command, Domain, Grant};
use haru_mcp::Backend;
use haru_model::Result;
use serde_json::Value;
use std::{
    fs,
    io::{BufRead, BufReader, Write},
    path::{Path, PathBuf},
    process::{Child, ChildStdout, Stdio},
    sync::{Arc, Mutex},
};

pub fn local(root: PathBuf) -> Backend {
    Arc::new(move |g, c| local_call(&root, g, c).map_err(|e| e.to_string()))
}
fn directory(path: &Path) -> Result<()> {
    use std::os::unix::fs::DirBuilderExt;
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(path)?;
    if path.is_symlink() {
        return Err("Refusing a symlink library".into());
    }
    Ok(())
}
fn local_call(root: &Path, g: &Grant, c: &Command) -> Result<Value> {
    let name = g.domain.name();
    let folder = root.join(name);
    let db = folder.join(format!("{}.sqlite", name.to_lowercase()));
    if db.is_symlink() || folder.join("protection-v1").try_exists()? {
        return Err("Use the owning signed app for protected storage".into());
    }
    if !db.try_exists()? && c.required() == Access::Read {
        return Err("No local library here. Check --root or create an item first.".into());
    }
    directory(&folder)?;
    let index = root.join("Integration");
    let path = index.join("entities.sqlite");
    let index = if g.domain != Domain::Journal && c.required() != Access::Read {
        directory(&index)?;
        if path.is_symlink() {
            return Err("Refusing a symlink index".into());
        }
        path.to_str()
    } else {
        None
    };
    let mut store = haru_core::Store::open(db.to_str().ok_or("Invalid library path")?, g.domain)?;
    haru_core::execute(&mut store, g, c, index)
}

struct Host {
    process: Child,
    output: BufReader<ChildStdout>,
}
impl Drop for Host {
    fn drop(&mut self) {
        drop(self.process.stdin.take());
        let _ = self.process.kill();
        let _ = self.process.wait();
    }
}
impl Host {
    fn open(root: &Path, g: &Grant) -> Result<Self> {
        let name = format!("Haru{}", g.domain.name());
        let folder = root.join(format!("{name}.app/Contents/MacOS"));
        let binary = folder.join(&name);
        // Older app builds ignore unknown arguments and start the GUI.
        let marker = b"--haru-automation-v1";
        if ![binary.clone(), folder.join(format!("{name}.debug.dylib"))]
            .iter()
            .any(|path| {
                fs::read(path).is_ok_and(|bytes| bytes.windows(marker.len()).any(|w| w == marker))
            })
        {
            return Err(format!(
                "Build the signed {name} app with automation support in {}",
                root.display()
            )
            .into());
        }
        let mut process = std::process::Command::new(binary)
            .arg("--haru-automation-v1")
            .env_remove("HARU_TEST_DIR")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?;
        let output = BufReader::new(process.stdout.take().ok_or("Missing output pipe")?);
        let mut host = Self { process, output };
        writeln!(
            host.process.stdin.as_mut().unwrap(),
            "{}",
            serde_json::to_string(g)?
        )?;
        Ok(host)
    }
    fn call(&mut self, c: &Command) -> Result<Value> {
        writeln!(
            self.process.stdin.as_mut().unwrap(),
            "{}",
            serde_json::to_string(c)?
        )?;
        let mut line = String::new();
        if self.output.read_line(&mut line)? == 0 {
            return Err("App host disconnected. Check the item before retrying a write.".into());
        }
        let mut response: Value = serde_json::from_str(&line)?;
        if response.get("result").is_none() && response.get("error").is_none() {
            return Err("Unexpected host response".into());
        }
        Ok(response.take())
    }
}
pub fn signed(root: PathBuf) -> Backend {
    let hosts = Domain::ALL.map(|d| (d, Mutex::new(None::<Host>)));
    Arc::new(move |g, c| {
        let mut slot = hosts
            .iter()
            .find(|(d, _)| *d == g.domain)
            .unwrap()
            .1
            .lock()
            .map_err(|_| "Host unavailable")?;
        if slot.is_none() {
            *slot = Some(Host::open(&root, g).map_err(|e| e.to_string())?)
        }
        match slot.as_mut().unwrap().call(c) {
            Ok(mut reply) => {
                if let Some(error) = reply["error"].as_str() {
                    if reply["closed"] == true {
                        *slot = None;
                    }
                    Err(error.into())
                } else {
                    Ok(reply["result"].take())
                }
            }
            Err(e) => {
                *slot = None;
                Err(e.to_string())
            }
        }
    })
}
