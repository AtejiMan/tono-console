# tono-console

[![CI](https://github.com/AtejiMan/tono-console/actions/workflows/ci.yml/badge.svg)](https://github.com/AtejiMan/tono-console/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/AtejiMan/tono-console)](https://github.com/AtejiMan/tono-console/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

**Stop console windows from flashing on your screen when AI coding agents, scheduled tasks and background programs
run commands on Windows, without losing sight of what they ran.**

Coding agents (Claude Code, Codex, OpenCode and the like) and automation start many short console programs: `git`,
`cmd /c`, build tools, scripts. On Windows each one can pop up a console window that steals focus for a moment.
tono-console takes over as the Windows default terminal and decides per console:

- **opened by you from Explorer** (Start menu, Win+R, a shortcut) → shown exactly as before, in your usual terminal;
- **opened by anything else** → run hidden, and recorded.

Nothing is thrown away. Every hidden console can be listed, attached to and read later: who launched it, its command
line, start and end time, duration, exit code and output.

## Install

Download `tono-console-<version>-windows-x64.zip` from
[Releases](https://github.com/AtejiMan/tono-console/releases/latest), unpack it to a folder of your own (for example
`%LOCALAPPDATA%\tono-console\bin`) and run:

```powershell
tono-console default-host enable    # become the default terminal (the previous values are backed up)
```

Requires Windows 11 and Windows Terminal (or Windows Terminal Preview), whose OpenConsole hosts the handed-off console.
`tono-console default-host disable` restores the previous default terminal.

## Use

```powershell
tono-console ls                     # hidden consoles running now
tono-console attach <name>          # watch or type into one of them
tono-console history                # every console received: launcher, decision, exit code, duration
tono-console history <id>           # one run in full, with its saved output
tono-console default-host status    # what is registered now
```

`history` prints one line per run with the columns `ID STARTED DECISION EXIT MS PROGRAM PARENT COMMAND`.

## What it does under the hood

Windows 11 hands every new console to the program registered under `HKCU\Console\%%Startup`. tono-console registers
a COM server there and, for each console it receives:

| Step | What happens |
|---|---|
| Find the launcher | The client's parent and command line are read with `NtQueryInformationProcess` at the least access that answers. A parent is trusted only if it is older than the client, so a recycled pid cannot pass as Explorer. |
| Decide | Explorer as the parent → the console is relayed to the terminal that was the default before. Anything else → hidden. |
| Host hidden | The program runs in a ConPTY session with a terminal model, so a later `attach` repaints exactly what it showed. The session lives as long as the console, so a batch file that exits does not kill what it started. |
| Record | A `start` line is written on receipt and an `end` line on exit to `%LOCALAPPDATA%\tono-console\history\history.jsonl`, with the raw output beside it (4 MiB per console, 512 MiB in all, oldest pruned first). A run cut off by a crash or logoff still shows up. |
| Stay fast | One standby server is already waiting for the next console, so hiding one costs no process launch (median start 128 ms vs 110 ms for the stock console host). |
| Stay safe | `enable` and `disable` back up and restore the registry pair, undo a half-written pair, and restore a value only while it still holds what tono-console wrote. A standby is never started elevated or inside a job that forbids breakaway. |

## Build and test

```powershell
cargo fmt --all -- --check
cargo clippy --all-targets -- -D warnings
cargo test --lib --bins
cargo test --test e2e -- --test-threads=2
cargo build --release
```

`tests/scenarios.ps1` runs 13 side-effect scenarios against the live default-terminal setting and always restores it
at the end. Design notes and test results (in Korean) are in [docs/plan.md](docs/plan.md).

## Credits and license

The session layer (ConPTY host, named-pipe protocol, attach client, terminal snapshot, legacy console support) comes
from [wmux](https://github.com/shoji-labs/wmux) 0.6.1 by HomeOps (MIT); the first commit of this repository is that
code unchanged, so `git diff` from it shows exactly what tono-console adds. See [NOTICE.md](NOTICE.md) and
[LICENSE-wmux](LICENSE-wmux). tono-console is MIT licensed ([LICENSE](LICENSE)).
