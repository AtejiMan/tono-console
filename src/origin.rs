//! tono-console: who started a handed-off console program.
//!
//! The handoff gives us the client process. Its parent and command line come
//! from `NtQueryInformationProcess`, opened with the least access that answers
//! (`PROCESS_QUERY_LIMITED_INFORMATION`). The parent is only trusted when it
//! is older than the client: a parent that exited may have left its pid to a
//! newer, unrelated process.

use std::ffi::c_void;

use windows_sys::Wdk::System::Threading::{
    NtQueryInformationProcess, ProcessBasicInformation, ProcessCommandLineInformation,
};
use windows_sys::Win32::Foundation::{CloseHandle, FILETIME, HANDLE, UNICODE_STRING};
use windows_sys::Win32::System::Threading::{
    GetProcessTimes, OpenProcess, QueryFullProcessImageNameW, PROCESS_BASIC_INFORMATION,
    PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
};

/// What is known about a console program and its launcher. Every field can be
/// missing: a process may exit, or refuse access, while we look.
#[derive(Debug, Clone, Default)]
pub struct Origin {
    pub pid: u32,
    pub image: Option<String>,
    pub command_line: Option<String>,
    pub parent_pid: Option<u32>,
    pub parent_image: Option<String>,
}

struct Process(HANDLE);

impl Process {
    fn open(pid: u32) -> Option<Process> {
        let handle = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) };
        (!handle.is_null()).then_some(Process(handle))
    }
}

impl Drop for Process {
    fn drop(&mut self) {
        unsafe {
            CloseHandle(self.0);
        }
    }
}

fn image(process: HANDLE) -> Option<String> {
    let mut buf = vec![0u16; 32 * 1024];
    let mut len = buf.len() as u32;
    let ok = unsafe {
        QueryFullProcessImageNameW(process, PROCESS_NAME_WIN32, buf.as_mut_ptr(), &mut len)
    };
    (ok != 0).then(|| String::from_utf16_lossy(&buf[..len as usize]))
}

fn created_at(process: HANDLE) -> Option<u64> {
    let zero = FILETIME {
        dwLowDateTime: 0,
        dwHighDateTime: 0,
    };
    let (mut created, mut exited, mut kernel, mut user) = (zero, zero, zero, zero);
    let ok = unsafe { GetProcessTimes(process, &mut created, &mut exited, &mut kernel, &mut user) };
    (ok != 0).then_some(((created.dwHighDateTime as u64) << 32) | created.dwLowDateTime as u64)
}

fn parent_pid(process: HANDLE) -> Option<u32> {
    let mut info: PROCESS_BASIC_INFORMATION = unsafe { std::mem::zeroed() };
    let mut len = 0u32;
    let status = unsafe {
        NtQueryInformationProcess(
            process,
            ProcessBasicInformation,
            &mut info as *mut _ as *mut c_void,
            std::mem::size_of::<PROCESS_BASIC_INFORMATION>() as u32,
            &mut len,
        )
    };
    (status >= 0).then_some(info.InheritedFromUniqueProcessId as u32)
}

fn command_line(process: HANDLE) -> Option<String> {
    let mut len = 0u32;
    unsafe {
        NtQueryInformationProcess(
            process,
            ProcessCommandLineInformation,
            std::ptr::null_mut(),
            0,
            &mut len,
        );
    }
    if len == 0 {
        return None;
    }
    // u64 elements keep the UNICODE_STRING header aligned.
    let mut buf = vec![0u64; (len as usize).div_ceil(8)];
    let status = unsafe {
        NtQueryInformationProcess(
            process,
            ProcessCommandLineInformation,
            buf.as_mut_ptr() as *mut c_void,
            len,
            &mut len,
        )
    };
    if status < 0 {
        return None;
    }
    let text = unsafe { &*(buf.as_ptr() as *const UNICODE_STRING) };
    if text.Buffer.is_null() {
        return None;
    }
    let units = unsafe { std::slice::from_raw_parts(text.Buffer, (text.Length / 2) as usize) };
    Some(String::from_utf16_lossy(units))
}

/// Looks up a client by pid. Never fails: what cannot be read stays `None`.
pub fn of_pid(pid: u32) -> Origin {
    let mut origin = Origin {
        pid,
        ..Origin::default()
    };
    let Some(client) = Process::open(pid) else {
        return origin;
    };
    origin.image = image(client.0);
    origin.command_line = command_line(client.0);
    let client_created = created_at(client.0);
    if let Some(ppid) = parent_pid(client.0) {
        origin.parent_pid = Some(ppid);
        if let Some(parent) = Process::open(ppid) {
            let older = matches!(
                (created_at(parent.0), client_created),
                (Some(p), Some(c)) if p <= c
            );
            if older {
                origin.parent_image = image(parent.0);
            }
        }
    }
    origin
}

/// Ends every process descended from `root`, deepest first. A pid is only
/// followed when the child is younger than its parent, so a reused pid never
/// pulls an unrelated process into the tree.
pub fn kill_descendants(root: u32) {
    use windows_sys::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W,
        TH32CS_SNAPPROCESS,
    };
    use windows_sys::Win32::System::Threading::{TerminateProcess, PROCESS_TERMINATE};

    let mut pairs: Vec<(u32, u32)> = Vec::new();
    unsafe {
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snap.is_null() || snap == windows_sys::Win32::Foundation::INVALID_HANDLE_VALUE {
            return;
        }
        let mut entry: PROCESSENTRY32W = std::mem::zeroed();
        entry.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
        if Process32FirstW(snap, &mut entry) != 0 {
            loop {
                pairs.push((entry.th32ProcessID, entry.th32ParentProcessID));
                if Process32NextW(snap, &mut entry) == 0 {
                    break;
                }
            }
        }
        CloseHandle(snap);
    }
    let created = |pid: u32| Process::open(pid).and_then(|p| created_at(p.0));
    let mut tree: Vec<u32> = Vec::new();
    let mut frontier = vec![(root, created(root))];
    while let Some((parent, parent_created)) = frontier.pop() {
        for &(pid, ppid) in &pairs {
            if ppid != parent || pid == root || tree.contains(&pid) {
                continue;
            }
            let child_created = created(pid);
            let younger = match (parent_created, child_created) {
                (Some(p), Some(c)) => c >= p,
                _ => false,
            };
            if younger {
                tree.push(pid);
                frontier.push((pid, child_created));
            }
        }
    }
    for pid in tree.into_iter().rev() {
        unsafe {
            let handle = OpenProcess(PROCESS_TERMINATE, 0, pid);
            if !handle.is_null() {
                TerminateProcess(handle, 1);
                CloseHandle(handle);
            }
        }
    }
}

/// The file name of a full image path, lowercased: `explorer.exe`.
pub fn file_name(image: &str) -> String {
    std::path::Path::new(image)
        .file_name()
        .map(|f| f.to_string_lossy().to_ascii_lowercase())
        .unwrap_or_default()
}

/// Whether a console was opened by the person at the desktop.
///
/// Explorer is the parent of everything started from the Start menu, Win+R,
/// the taskbar, the desktop, a shortcut or a double-click in a folder. A
/// program that asks the shell to open something (`start x.bat`,
/// `Invoke-Item`) runs it itself, so it stays the parent and is not mistaken
/// for the owner.
pub fn opened_by_owner(origin: &Origin) -> bool {
    origin
        .parent_image
        .as_deref()
        .is_some_and(|p| file_name(p) == "explorer.exe")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn this_process_is_described() {
        let me = of_pid(std::process::id());
        assert!(me.image.as_deref().is_some_and(|i| i.ends_with(".exe")));
        assert!(me.command_line.is_some());
        assert!(me.parent_pid.is_some());
    }

    #[test]
    fn only_explorer_as_parent_counts_as_the_owner() {
        let mut origin = Origin {
            parent_image: Some(r"C:\Windows\explorer.exe".into()),
            ..Origin::default()
        };
        assert!(opened_by_owner(&origin));
        origin.parent_image = Some(r"C:\Program Files\nodejs\node.exe".into());
        assert!(!opened_by_owner(&origin));
        origin.parent_image = None;
        assert!(!opened_by_owner(&origin));
    }
}
