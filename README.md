# tono-console

Keeps console windows opened by agents, scheduled tasks and background programs off your screen on Windows, and
keeps every one of them inspectable afterwards: what is running now, the history of past runs, which program launched
each console, start and end time, exit code and output.

Ordinary cmd and PowerShell use is unchanged: a console you open from Explorer is shown as before.

## How it works

Windows 11 lets one program take over every new console as the **default terminal** (`HKCU\Console\%%Startup`).
tono-console registers itself there as a COM server and decides per console:

- launched from Explorer → handed on to the terminal you used before, visible as usual;
- launched by anything else → hosted hidden in a ConPTY session and recorded.

Hidden sessions can be listed and attached to from any terminal, and each run is appended to
`%LOCALAPPDATA%\tono-console\history\history.jsonl`. One standby server waits in advance, so hiding a console does
not cost a process launch.

```powershell
tono-console default-host enable    # take over new consoles (backs up the previous values)
tono-console ls                     # sessions running now
tono-console history [id]           # past runs: launcher, times, exit code; with an id, its output
tono-console attach <name>          # look at a hidden console
tono-console default-host status    # what is registered now
tono-console default-host disable   # restore the previous default terminal
```

Requires Windows 11 with Windows Terminal (or Windows Terminal Preview) installed, for its OpenConsole.

## Build and test

```powershell
cargo fmt --all -- --check
cargo clippy --all-targets -- -D warnings
cargo test --lib --bins
cargo test --test e2e -- --test-threads=2
cargo build --release
```

`tests/scenarios.ps1` changes the default terminal on the live computer and always restores it at the end.

## Origin and license

tono-console started from [wmux](https://github.com/shoji-labs/wmux) 0.6.1 (MIT), a terminal session manager for
Windows. The first commit is that copy unchanged, so `git diff` from it shows everything tono-console changed. See
[NOTICE.md](NOTICE.md) and [LICENSE-wmux](LICENSE-wmux). tono-console's own changes are under the MIT license
([LICENSE](LICENSE)). Design notes and gate results (in Korean) are in [docs/plan.md](docs/plan.md).
