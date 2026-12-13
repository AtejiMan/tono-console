# tono-console

Consoles opened by agents, workers, scheduled tasks or background apps never appear on the owner's screen, and every
console stays inspectable on demand (running now, history, who launched it, start/stop, duration, exit code, output).
Lightweight, and no compatibility regressions in ordinary cmd/PowerShell use.

- **Plan and decisions:** [docs/plan.md](docs/plan.md). Gate results are recorded there.
- **Base code:** a copy of wmux 0.6.1 ([NOTICE.md](NOTICE.md)). The first commit is the unchanged copy; `git diff 1bd7796`
  shows what we changed. wmux's own notes ([docs/wmux-CLAUDE.md](docs/wmux-CLAUDE.md)) still describe the module layout
  and the test commands.
- **Repository:** `AtejiMan/tono-console` (public). Commit with the GitHub noreply address, never a personal email.
- **Issues:** this repository's GitHub Issues.
- **Language:** Rust. Distribution to other computers is a pinned release binary (tono-home `agents/releases.json`),
  so other computers need no Rust toolchain.
- **Screens** (tray, list/history viewer) go through `tono-design` mockups before they are built.

## Testing on a live computer

`tono-console default-host enable` changes `HKCU\Console\%%Startup` for every console the user starts. Test on MAIN
(where the owner saw the flashes) and always restore in a `finally`: `default-host disable`, then compare both values
with what was there before. MAIN's values before any test are `{B23D10C0-E52E-411E-9D5B-C09FDF709C7D}` for both
(Console Host). Run the COM server from a copy under `%LOCALAPPDATA%\tono-console\bin`, not from `target\`, so a
rebuild does not fight a running server.

```powershell
cargo fmt --all -- --check
cargo clippy --all-targets -- -D warnings
cargo test --lib --bins
cargo test --test e2e -- --test-threads=2
cargo build --release
# side-effect scenarios on the live computer (enables, then always restores):
pwsh -File tests/scenarios.ps1
```

Rule in force: a console whose parent is Explorer is shown as before; every other handed-off
console is hidden and recorded (`tono-console history`). Results and remaining risks: [docs/plan.md](docs/plan.md).
