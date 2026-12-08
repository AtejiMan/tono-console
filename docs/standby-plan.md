# Warm standby for the handoff server (plan, 2026-12-09)

## Problem

Each handed-off console makes COM start a new `tono-console.exe com-server` (`REGCLS_SINGLEUSE`, one process per
console). Measured on MAIN: 149–194 ms to start `cmd /c exit 0` hidden, against 97 ms for a visible conhost window.
The owner wants no added delay and no change in isolation (one process per console).

## Design

- A **standby** is a `com-server` that has already registered the class object (`REGCLS_SINGLEUSE`) and waits. COM
  hands the next activation to a running registered class object before it starts `LocalServer32`, so the next
  console skips process start-up.
- At most one standby: it holds the named mutex `Local\tono-console-standby` while it waits. A new standby that
  cannot take the mutex exits at once.
- When any `com-server` receives a handoff (hidden, shown or relayed), it starts the next standby
  (`tono-console com-server --standby`, `DETACHED_PROCESS | CREATE_NO_WINDOW`) after it has released the mutex.
- A standby waits without the 30 s timeout. It exits when:
  - the named event `Local\tono-console-stop` is set (`default-host disable`, and the installer before replacing the
    executable), or
  - a check every 60 s finds tono-console is no longer the delegation terminal, or that its own executable is not the
    one `LocalServer32` names (an update).
- If no standby is waiting (first console after logon, two consoles at once, a standby that died), COM starts
  `LocalServer32` as today, so the worst case is today's behaviour.

## Done when

- Start cost of a hidden `cmd /c exit 0` (20 sequential runs, standby warm) is at or below the conhost baseline
  measured the same way.
- `tests/scenarios.ps1` passes all scenarios; after `disable` no `tono-console` process remains within 5 s.
- Exactly one standby process exists while enabled and idle; twenty concurrent consoles leave exactly one standby.

## GSTACK REVIEW REPORT (plan-eng-review, gstack 1.109.2.0, 2026-12-09)

Target: this file. Run without per-finding questions: the owner approved the plan ("어 그렇게 만들어"), so the
fixes below are the implementation and proof that this approval requires, not new scope.

### Scope Challenge

- Existing parts: `com_server_main` already registers `REGCLS_SINGLEUSE` and revokes after one handoff
  (`src/handoff.rs:654`, `:665`). The standby is the same function without the 30 s timeout
  (`src/handoff.rs:83`, `:663`) plus a spawn. No new module is needed. Size: 1 file changed (`handoff.rs`), a small
  change in `default_host.rs` for the stop event, 1 test script. Scope accepted as-is.
- Premise to verify by probe, not assumed: COM gives a `LOCAL_SERVER` activation to a class object that a running
  process registered, before starting `LocalServer32` (the documented running-class-table lookup). [unverified → G-S1]

### 1. Architecture

Second shape considered: one resident `REGCLS_MULTIPLEUSE` server that hosts every console on its own threads. It
removes start cost for every console, even concurrent ones, but one crash ends every hidden console. That breaks
the isolation the owner kept (`docs/plan.md`, v2 item 2). Pick: the standby, which keeps one process per console.

Findings:

- [CRITICAL] (confidence: 8/10) standby-plan.md "named event `Local\tono-console-stop` is set" — a manual-reset
  event that `disable` sets stays set after a later `enable`. Every new standby would then exit at once and the
  benefit would vanish without notice. Fix: `enable` resets the event; a standby checks it only while waiting.
- [CRITICAL] (confidence: 7/10) spawn of the next standby — a `com-server` started by COM may run inside a job
  object with kill-on-close. A child in that job dies with it. Fix: spawn with `CREATE_BREAKAWAY_FROM_JOB`, and on
  `ERROR_ACCESS_DENIED` spawn without it. The scenario test checks that the standby outlives its parent.
- [INFORMATIONAL] (confidence: 7/10) the mutex — if a standby is killed, the mutex is abandoned. The next taker gets
  `WAIT_ABANDONED`, which must count as acquired, or no standby ever starts again.
- [INFORMATIONAL] (confidence: 6/10) the update check — comparing the executable to `LocalServer32` every 60 s is
  enough. Installing a new binary also sets the stop event, so the old standby releases the file at once.

Red flags: none. There is one owner for standby state (the mutex), and no new interface.

### 2. Code quality

- The standby and the per-console path must share one function. Only the timeout and the spawn differ, passed as a
  flag. Two copies of the handoff wait would drift.

### 3. Tests

- G-S1 (premise): with a standby waiting, the next hidden console is received by the standby's pid. The history
  record must show that pid, not a new one.
- S15: idle and enabled → exactly 1 standby. S16: 20 concurrent → after they settle, exactly 1 standby.
  S17: `disable` → 0 `tono-console` processes within 5 s. S18: enable → disable → enable → a standby exists
  (catches the event finding). S19: kill the standby → the next console still works, and a standby is back.
- Unit: abandoned-mutex acquisition counts as owned.

### 4. Performance

- S8 measured cold path 149–194 ms [measured: tests/scenarios.ps1 runs, 2026-12-09], conhost 97 ms
  [measured: probe.ps1 baseline, 5 runs — re-measure with 20 runs before the gate]. Gate: warm hidden start
  ≤ conhost baseline in the same run.

REALITY: premise-table finding 1 unverified (COM running-class lookup) docs/standby-plan.md:9
REALITY: already-done pass no standby in history src/handoff.rs (git log: 3 commits, none about standby)
REALITY: surface-check pass flags/functions named exist (REGCLS_SINGLEUSE, CoRevokeClassObject) src/handoff.rs:654
REALITY: binding-decisions pass one process per console kept docs/plan.md (v2 item 2)
REALITY: numbers finding conhost baseline from 5 runs, re-measure with 20 docs/standby-plan.md:6
REALITY: deferred-asks pass no linked issue docs/standby-plan.md:1
REALITY: pr-count pass direct commits to main, no PR flow in this repo AGENTS.md

## Pre-Landing Review (gstack /review, 2026-12-09)

Specialists: security, state-machines, testing, simplification, cross-cutting, and the edge-case audit. Codex outside
voice was skipped: the Codex account's weekly limit was full, and its credits were not spent without the owner.

| Finding (sources) | Disposition |
| --- | --- |
| `enable` from an elevated shell, or inside an agent's job, starts a standby chain that keeps that privilege, job and environment. Job close kills hidden consoles (cross-cutting, edge-case, security) | Fixed: `enable` starts no standby. Only COM-started servers spawn one, never when elevated. A job that forbids breakaway gets no standby, so there is no in-job fallback |
| Stray standby after `disable`; `Local\` stop event dies with its last handle (state-machines, security) | Fixed: no spawn when disabled or stopped; a new standby checks before taking anything |
| Old or moved binary keeps serving; plain substring path compare (state-machines, cross-cutting, edge-case, security) | Fixed: spawn from the `LocalServer32` executable; compare canonical paths, so a binary moved aside by an update leaves within 60 s |
| Exit while a handoff call is in flight (state-machines) | Fixed: in-flight counter, up to 5 s wait after revoke |
| Spawn on the console's critical path (edge-case) | Fixed: spawn on a separate thread |
| Standby inherits and locks the caller's working directory (security) | Fixed: working directory is the executable's folder |
| No unit tests for the mutex and the wait; S18 could not see a stale stop; G-S1 indirect; S19 might kill nothing (testing) | Fixed: 5 unit tests; S18 holds the event open; G-S1 compares `server_pid` in the history; S19 checks a standby existed |
| `wide()` duplicated (simplification) | Fixed: one shared `default_host::wide` |
| winget link name still `wmux.exe` (cross-cutting) | Fixed |

## Result (MAIN, 2026-12-09, `tests/scenarios.ps1`)

All scenarios pass except the start-cost gate. Hidden start median is 128 ms (max 140), against conhost median 110 ms
(max 149) in the same run [measured]. Before the standby it was 149–194 ms. The remaining ~18 ms is the process
Windows Terminal's console engine (`OpenConsole.exe`) starts for every handed-off console. It is packaged COM that only
Windows starts, so a standby of ours cannot replace it. The worst case is now below conhost's.
