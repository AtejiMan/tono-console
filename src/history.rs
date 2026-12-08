//! tono-console: a record of every console the handoff saw.
//!
//! `%LOCALAPPDATA%\tono-console\history\` holds `history.jsonl`, one line per
//! event, and `<id>.log`, the raw output of each hidden console. A console
//! writes a `start` line when it is received and an `end` line when its
//! console closes, so one that never ends (logoff, a crash) still shows up.
//!
//! Limits are defaults chosen to keep the store small, not owner decisions:
//! each output file stops growing at [`OUTPUT_CAP`] and says so, and the
//! oldest output files are deleted once all of them pass [`STORE_CAP`].

use std::fs::{self, File, OpenOptions};
use std::io::{BufRead, Write};
use std::path::PathBuf;

use serde_json::{json, Value};

use crate::origin::Origin;

pub const OUTPUT_CAP: u64 = 4 * 1024 * 1024;
pub const STORE_CAP: u64 = 512 * 1024 * 1024;
/// `history.jsonl` is moved to `history.1.jsonl` past this size.
const JOURNAL_CAP: u64 = 32 * 1024 * 1024;

const JOURNAL: &str = "history.jsonl";
const OLD_JOURNAL: &str = "history.1.jsonl";

pub fn dir() -> Option<PathBuf> {
    let base = std::env::var_os("LOCALAPPDATA")?;
    Some(PathBuf::from(base).join("tono-console").join("history"))
}

pub fn now() -> String {
    chrono::Local::now()
        .format("%Y-%m-%dT%H:%M:%S%.3f%:z")
        .to_string()
}

/// Unique per console: the time it arrived and the client's pid.
pub fn new_id(pid: u32) -> String {
    format!("{}-{pid}", chrono::Local::now().format("%Y%m%d-%H%M%S%.3f"))
}

/// Appends one event. A single short write to a file opened for append lands
/// whole even when several consoles finish at once.
pub fn append(event: &Value) {
    let Some(dir) = dir() else { return };
    if fs::create_dir_all(&dir).is_err() {
        return;
    }
    let path = dir.join(JOURNAL);
    if fs::metadata(&path).is_ok_and(|m| m.len() > JOURNAL_CAP) {
        let _ = fs::rename(&path, dir.join(OLD_JOURNAL));
    }
    let mut line = event.to_string();
    line.push('\n');
    if let Ok(mut f) = OpenOptions::new().create(true).append(true).open(&path) {
        let _ = f.write_all(line.as_bytes());
    }
}

pub fn start_event(
    id: &str,
    session: &str,
    origin: &Origin,
    decision: &str,
    reason: &str,
) -> Value {
    json!({
        "event": "start",
        "id": id,
        "at": now(),
        "session": session,
        "decision": decision,
        "reason": reason,
        "pid": origin.pid,
        // The tono-console process that received the console: a standby's
        // pid shows the warm path was used.
        "server_pid": std::process::id(),
        "image": origin.image,
        "command_line": origin.command_line,
        "parent_pid": origin.parent_pid,
        "parent_image": origin.parent_image,
    })
}

/// The raw output of one hidden console, capped.
pub struct Output {
    path: Option<PathBuf>,
    file: Option<File>,
    pub total: u64,
    pub saved: u64,
}

impl Output {
    pub fn create(id: &str) -> Output {
        let path = dir().map(|d| d.join(format!("{id}.log")));
        let file = path.as_ref().and_then(|p| {
            fs::create_dir_all(p.parent()?).ok()?;
            File::create(p).ok()
        });
        Output {
            path,
            file,
            total: 0,
            saved: 0,
        }
    }

    pub fn path(&self) -> Option<&PathBuf> {
        self.path.as_ref()
    }

    pub fn write(&mut self, chunk: &[u8]) {
        self.total += chunk.len() as u64;
        let Some(file) = self.file.as_mut() else {
            return;
        };
        let room = OUTPUT_CAP.saturating_sub(self.saved) as usize;
        let take = room.min(chunk.len());
        if take > 0 && file.write_all(&chunk[..take]).is_ok() {
            self.saved += take as u64;
        }
        if take < chunk.len() {
            let _ = file.write_all(b"\r\n[tono-console: output beyond 4 MiB was not saved]\r\n");
            self.file = None;
        }
    }
}

/// Deletes the oldest output files until all of them fit in [`STORE_CAP`].
pub fn prune() {
    let Some(dir) = dir() else { return };
    let Ok(entries) = fs::read_dir(&dir) else {
        return;
    };
    let mut logs: Vec<(std::time::SystemTime, u64, PathBuf)> = entries
        .flatten()
        .filter(|e| e.path().extension().is_some_and(|x| x == "log"))
        .filter_map(|e| {
            let meta = e.metadata().ok()?;
            Some((meta.modified().ok()?, meta.len(), e.path()))
        })
        .collect();
    let mut total: u64 = logs.iter().map(|l| l.1).sum();
    if total <= STORE_CAP {
        return;
    }
    logs.sort_by_key(|l| l.0);
    for (_, len, path) in logs {
        if total <= STORE_CAP {
            break;
        }
        if fs::remove_file(&path).is_ok() {
            total -= len;
        }
    }
}

/// One console, its start and end merged.
#[derive(Debug, Default, Clone)]
pub struct Entry {
    pub id: String,
    pub start: Value,
    pub end: Option<Value>,
}

/// Every recorded console, oldest first.
pub fn read() -> Vec<Entry> {
    let Some(dir) = dir() else { return Vec::new() };
    let mut entries: Vec<Entry> = Vec::new();
    let mut index = std::collections::HashMap::new();
    for name in [OLD_JOURNAL, JOURNAL] {
        let Ok(file) = File::open(dir.join(name)) else {
            continue;
        };
        for line in std::io::BufReader::new(file).lines().map_while(Result::ok) {
            let Ok(event) = serde_json::from_str::<Value>(&line) else {
                continue;
            };
            let Some(id) = event["id"].as_str().map(str::to_string) else {
                continue;
            };
            match event["event"].as_str() {
                Some("start") => {
                    index.insert(id.clone(), entries.len());
                    entries.push(Entry {
                        id,
                        start: event,
                        end: None,
                    });
                }
                Some("end") => {
                    if let Some(&i) = index.get(&id) {
                        entries[i].end = Some(event);
                    }
                }
                _ => {}
            }
        }
    }
    entries
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn output_stops_at_the_cap_and_counts_the_rest() {
        let tmp = std::env::temp_dir().join(format!("tc-out-{}", std::process::id()));
        let mut out = Output {
            path: Some(tmp.clone()),
            file: Some(File::create(&tmp).unwrap()),
            total: 0,
            saved: 0,
        };
        let chunk = vec![b'x'; 1024 * 1024];
        for _ in 0..5 {
            out.write(&chunk);
        }
        assert_eq!(out.total, 5 * 1024 * 1024);
        assert_eq!(out.saved, OUTPUT_CAP);
        drop(out);
        let len = fs::metadata(&tmp).unwrap().len();
        assert!(len > OUTPUT_CAP && len < OUTPUT_CAP + 100);
        let _ = fs::remove_file(tmp);
    }
}
