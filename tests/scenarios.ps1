$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System; using System.Collections.Concurrent; using System.Runtime.InteropServices; using System.Text; using System.Threading;
public static class WinWatch {
    delegate void WinEventProc(IntPtr h, uint ev, IntPtr hwnd, int idObject, int idChild, uint thread, uint time);
    [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint min, uint max, IntPtr mod, WinEventProc proc, uint pid, uint tid, uint flags);
    [DllImport("user32.dll")] static extern bool UnhookWinEvent(IntPtr h);
    [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint a, uint b);
    [DllImport("user32.dll")] static extern bool PostThreadMessage(uint tid, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint f);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr h; public uint m; public IntPtr w; public IntPtr l; public uint t; public int x; public int y; }
    public static ConcurrentQueue<string> Seen = new ConcurrentQueue<string>();
    static uint tid; static WinEventProc keep; static Thread th;
    public static void Start() {
        var ready = new ManualResetEvent(false);
        th = new Thread(() => {
            tid = GetCurrentThreadId();
            keep = (h, ev, hwnd, o, c, t, tm) => {
                if (o != 0 || c != 0 || GetAncestor(hwnd, 2) != hwnd) return;
                var sb = new StringBuilder(256); GetClassName(hwnd, sb, 256); uint pid; GetWindowThreadProcessId(hwnd, out pid);
                string name = "?"; try { name = System.Diagnostics.Process.GetProcessById((int)pid).ProcessName; } catch {}
                Seen.Enqueue(DateTime.Now.ToString("HH:mm:ss.fff") + " " + sb + " " + name + "#" + pid);
            };
            var hook = SetWinEventHook(0x8002, 0x8002, IntPtr.Zero, keep, 0, 0, 0); // EVENT_OBJECT_SHOW, out of context
            ready.Set(); MSG m; while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) {} UnhookWinEvent(hook);
        }); th.IsBackground = true; th.Start(); ready.WaitOne();
    }
    public static void Stop() { PostThreadMessage(tid, 0x12, IntPtr.Zero, IntPtr.Zero); th.Join(2000); }
    public static string[] Take() { var l = new System.Collections.Generic.List<string>(); string s; while (Seen.TryDequeue(out s)) l.Add(s); return l.ToArray(); }
}
'@
$key = 'HKCU:\Console\%%Startup'
$before = Get-ItemProperty $key | Select-Object DelegationConsole, DelegationTerminal
$exe = Join-Path $env:LOCALAPPDATA 'tono-console\bin\tono-console.exe'
Get-Process tono-console -ErrorAction SilentlyContinue | Stop-Process -Force
Copy-Item 'C:\repos\tono-console\target\release\tono-console.exe' $exe -Force
$tmp = Join-Path $env:TEMP 'tc-scen'; Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue; New-Item -ItemType Directory $tmp | Out-Null
$hist = Join-Path $env:LOCALAPPDATA 'tono-console\history\history.jsonl'
$results = [System.Collections.Generic.List[string]]::new()
function Report($name, [bool]$ok, $detail) { $results.Add(("{0} {1}: {2}" -f $(if ($ok) {'PASS'} else {'FAIL'}), $name, $detail)) }
function Windows-Of($filter) { @([WinWatch]::Take() | Where-Object { $_ -match $filter }) }
function Last-End($pid_) {
    $lines = Get-Content $hist -Encoding utf8 | ForEach-Object { $_ | ConvertFrom-Json }
    $start = $lines | Where-Object { $_.event -eq 'start' -and $_.pid -eq $pid_ } | Select-Object -Last 1
    if (-not $start) { return $null }
    [pscustomobject]@{ start = $start; end = ($lines | Where-Object { $_.event -eq 'end' -and $_.id -eq $start.id } | Select-Object -Last 1) }
}
$consoleClass = 'ConsoleWindowClass|CASCADIA_HOSTING_WINDOW_CLASS|PseudoConsoleWindow'
function Standbys { @(Get-CimInstance Win32_Process -Filter "Name='tono-console.exe'" | Where-Object { $_.CommandLine -match '--standby' }) }
function Measure-Start($n) {
    $times = 1..$n | ForEach-Object {
        Start-Sleep -Milliseconds 300   # let a standby get ready, as between real commands
        $sw = [Diagnostics.Stopwatch]::StartNew(); (Start-Process cmd.exe -ArgumentList '/c', 'exit 0' -PassThru).WaitForExit(30000) | Out-Null; $sw.ElapsedMilliseconds
    } | Sort-Object
    [pscustomobject]@{ median = $times[[int]($n / 2)]; max = $times[-1] }
}
# Baseline before enabling: these 10 consoles are visible conhost windows on purpose.
$baseline = Measure-Start 10
[WinWatch]::Start()
try {
    & $exe default-host enable | Out-Null
    Start-Sleep 2
    [void][WinWatch]::Take()

    # S15 enable starts no standby from this shell; the first console's server does
    $none = (Standbys).Count
    (Start-Process cmd.exe -ArgumentList '/c', 'exit 0' -PassThru).WaitForExit(30000) | Out-Null; Start-Sleep 2
    $sb = Standbys
    Report 'S15 first console starts the one standby' ($none -eq 0 -and $sb.Count -eq 1) "after enable=$none after first console=$($sb.Count)"

    # G-S1 the waiting standby, not a new process, takes the next console
    $first = $sb | Select-Object -First 1
    $p = Start-Process cmd.exe -ArgumentList '/c', 'ping -n 3 127.0.0.1 >nul' -PassThru
    $p.WaitForExit(30000) | Out-Null; Start-Sleep 1
    $h = Last-End $p.Id
    Report 'G-S1 standby takes the console' ($h.start.server_pid -eq $first.ProcessId) "server_pid=$($h.start.server_pid) standby=$($first.ProcessId)"
    [void][WinWatch]::Take()

    # S1 agent-style launch
    $p = Start-Process cmd.exe -ArgumentList '/c', 'echo s1-out & exit 7' -PassThru; $p.WaitForExit(30000) | Out-Null; Start-Sleep 1
    $w = Windows-Of $consoleClass; $h = Last-End $p.Id
    Report 'S1 agent launch hidden' ($w.Count -eq 0 -and $h.end.exit_code -eq 7 -and (Get-Content $h.end.output_file -Raw) -match 's1-out') "windows=$($w -join ';') exit=$($h.end.exit_code) decision=$($h.start.decision) parent=$($h.start.parent_image)"

    # S2 parent exits at once, child keeps the console
    $f = Join-Path $tmp 's2.txt'
    $p = Start-Process cmd.exe -ArgumentList '/c', "start /b cmd /c `"ping -n 4 127.0.0.1 >nul & echo child-done> $f`"" -PassThru; $p.WaitForExit(30000) | Out-Null; Start-Sleep 6
    $w = Windows-Of $consoleClass; $h = Last-End $p.Id
    Report 'S2 child outlives parent' ((Test-Path $f) -and $w.Count -eq 0 -and $h.end.duration_ms -gt 2500) "file=$(Test-Path $f) windows=$($w.Count) duration_ms=$($h.end.duration_ms) exit=$($h.end.exit_code)"

    # S3 opened from Explorer is shown, as before
    $f = Join-Path $tmp 's3.txt'; $bat = Join-Path $tmp 's3.bat'
    Set-Content $bat "@echo off`r`necho shown> `"$f`"`r`nping -n 3 127.0.0.1 >nul" -Encoding ascii
    Start-Process explorer.exe -ArgumentList "`"$bat`""; Start-Sleep 6
    $w = Windows-Of 'ConsoleWindowClass'
    $s3 = Get-Content $hist -Encoding utf8 | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.decision -eq 'shown' } | Select-Object -Last 1
    Report 'S3 Explorer launch shown' ((Test-Path $f) -and $w.Count -ge 1 -and $s3) "file=$(Test-Path $f) windows=$($w -join ';') shown-record=$([bool]$s3) parent=$($s3.parent_image)"

    # S4 waiting for input stays alive and can be answered
    $f = Join-Path $tmp 's4.txt'
    $p = Start-Process cmd.exe -ArgumentList '/c', "set /p x=name? & call echo got %x%> $f" -PassThru; Start-Sleep 2
    $name = "cmd-$($p.Id)"; $running = (& $exe ls) -match $name
    & $exe send --session $name 'hello' | Out-Null; $p.WaitForExit(5000) | Out-Null; Start-Sleep 1
    $got = if (Test-Path $f) { (Get-Content $f -Raw).Trim() } else { '' }
    Report 'S4 input wait answerable' ([bool]$running -and $got -eq 'got hello') "listed=$([bool]$running) file='$got'"

    # S5 PowerShell that hides itself
    $p = Start-Process powershell.exe -ArgumentList '-NoProfile', '-WindowStyle', 'Hidden', '-Command', 'Write-Output s5; exit 9' -PassThru; $p.WaitForExit(30000) | Out-Null; Start-Sleep 1
    $w = Windows-Of $consoleClass; $h = Last-End $p.Id
    Report 'S5 powershell -WindowStyle Hidden' ($w.Count -eq 0 -and $h.end.exit_code -eq 9) "windows=$($w.Count) exit=$($h.end.exit_code)"

    # S6 large output does not block, file is capped
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process cmd.exe -ArgumentList '/c', 'for /L %i in (1,1,120000) do @echo line %i of a long output test to exceed the cap' -PassThru
    $done = $p.WaitForExit(120000); Start-Sleep 1; $h = Last-End $p.Id
    Report 'S6 large output' ($done -and $h.end.output_saved -eq 4194304 -and $h.end.output_bytes -gt 4194304) "finished=$done in $($sw.ElapsedMilliseconds) ms bytes=$($h.end.output_bytes) saved=$($h.end.output_saved)"

    # S7 twenty at once
    $ps = 1..20 | ForEach-Object { Start-Process cmd.exe -ArgumentList '/c', 'ping -n 2 127.0.0.1 >nul & exit 3' -PassThru }
    $ps | ForEach-Object { $_.WaitForExit(30000) | Out-Null }; Start-Sleep 3
    $codes = $ps | ForEach-Object { (Last-End $_.Id).end.exit_code }
    $w = Windows-Of $consoleClass
    Report 'S7 twenty concurrent' (@($codes | Where-Object { $_ -eq 3 }).Count -eq 20 -and $w.Count -eq 0) "exit3=$(@($codes | Where-Object { $_ -eq 3 }).Count)/20 windows=$($w.Count)"

    # S16 the burst leaves exactly one standby
    Start-Sleep 2
    Report 'S16 one standby after 20 at once' ((Standbys).Count -eq 1) "standbys=$((Standbys).Count)"

    # S8 start cost, standby warm, against the conhost baseline of this run
    $warm = Measure-Start 20
    Report 'S8 start cost' ($warm.median -le $baseline.median) "hidden median $($warm.median) ms (max $($warm.max)) vs conhost median $($baseline.median) ms (max $($baseline.max))"

    # S9 Korean output
    $p = Start-Process cmd.exe -ArgumentList '/c', 'chcp 65001 >nul & echo 한글출력' -PassThru; $p.WaitForExit(30000) | Out-Null; Start-Sleep 1; $h = Last-End $p.Id
    $txt = [IO.File]::ReadAllText($h.end.output_file, [Text.Encoding]::UTF8)
    Report 'S9 Korean output saved' ($txt -match '한글출력') "found=$($txt -match '한글출력')"

    # S10 kill from the command line
    $p = Start-Process cmd.exe -ArgumentList '/c', 'ping -n 60 127.0.0.1 >nul' -PassThru; Start-Sleep 2
    & $exe kill "cmd-$($p.Id)" | Out-Null; $gone = $p.WaitForExit(5000); Start-Sleep 1; $h = Last-End $p.Id
    Start-Sleep 1
    $ping = @(Get-CimInstance Win32_Process -Filter "Name='PING.EXE'" | Where-Object { $_.CommandLine -match '-n 60' }).Count
    $h = Last-End $p.Id
    Report 'S10 kill ends the whole console' ($gone -and $h.end -and $ping -eq 0) "exited=$gone end-recorded=$([bool]$h.end) children-left=$ping"

    # S11 server cannot start: Windows falls back to a console window and the program still runs
    Standbys | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }; Start-Sleep 1
    Rename-Item $exe "$exe.off"
    try {
        $p = Start-Process cmd.exe -ArgumentList '/c', 'ping -n 2 127.0.0.1 >nul & exit 5' -PassThru; $ok = $p.WaitForExit(60000)
        $w = Windows-Of 'ConsoleWindowClass'
        Report 'S11 fallback when server missing' ($ok -and $p.ExitCode -eq 5) "finished=$ok exit=$($p.ExitCode) windows=$($w.Count) (a visible window is the expected fallback)"
    } finally { Rename-Item "$exe.off" $exe }

    # S19 a killed standby: the next console still works and a standby comes back
    (Start-Process cmd.exe -ArgumentList '/c', 'exit 0' -PassThru).WaitForExit(30000) | Out-Null; Start-Sleep 2
    $had = (Standbys).Count
    Standbys | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    $p = Start-Process cmd.exe -ArgumentList '/c', 'exit 4' -PassThru; $ok = $p.WaitForExit(30000); Start-Sleep 2
    $w = Windows-Of $consoleClass
    Report 'S19 standby killed' ($had -eq 1 -and $ok -and $p.ExitCode -eq 4 -and $w.Count -eq 0 -and (Standbys).Count -eq 1) "killed=$had exit=$($p.ExitCode) windows=$($w.Count) standbys=$((Standbys).Count)"

    # S12 only the standby is left once every console ended
    Start-Sleep 2
    $left = @(Get-Process tono-console -ErrorAction SilentlyContinue).Count
    Report 'S12 nothing but the standby left' ($left -eq 1) "tono-console processes=$left"

    # S18 disable then enable again while something keeps the stop event alive:
    # enable must clear it, or no standby would ever start again
    $keep = [System.Threading.EventWaitHandle]::new($false, [System.Threading.EventResetMode]::ManualReset, 'Local\tono-console-stop')
    try {
        & $exe default-host disable | Out-Null
        $stale = $keep.WaitOne(0)
        & $exe default-host enable | Out-Null
        (Start-Process cmd.exe -ArgumentList '/c', 'exit 0' -PassThru).WaitForExit(30000) | Out-Null; Start-Sleep 2
        Report 'S18 re-enable clears a stale stop' ($stale -and (Standbys).Count -eq 1) "stop was set=$stale standbys=$((Standbys).Count)"
    } finally { $keep.Dispose() }

    # S17 disable ends the standby within 5 s
    & $exe default-host disable | Out-Null
    $deadline = (Get-Date).AddSeconds(5); while ((Get-Date) -lt $deadline -and @(Get-Process tono-console -ErrorAction SilentlyContinue).Count) { Start-Sleep -Milliseconds 200 }
    $left = @(Get-Process tono-console -ErrorAction SilentlyContinue).Count
    Report 'S17 disable leaves nothing running' ($left -eq 0) "tono-console processes=$left"
    & $exe default-host enable | Out-Null

    # S13 someone changed the terminal meanwhile; disable only undoes what is still ours
    Set-ItemProperty $key DelegationTerminal $before.DelegationTerminal
    & $exe default-host disable | Out-Null
    $now = Get-ItemProperty $key
    Report 'S13 partial restore' ($now.DelegationConsole -eq $before.DelegationConsole -and $now.DelegationTerminal -eq $before.DelegationTerminal) "console=$($now.DelegationConsole) terminal=$($now.DelegationTerminal)"
} finally {
    & $exe default-host disable 2>&1 | Out-Null
    [WinWatch]::Stop()
    $after = Get-ItemProperty $key | Select-Object DelegationConsole, DelegationTerminal
    if ($after.DelegationConsole -ne $before.DelegationConsole -or $after.DelegationTerminal -ne $before.DelegationTerminal) {
        Set-ItemProperty $key DelegationConsole $before.DelegationConsole; Set-ItemProperty $key DelegationTerminal $before.DelegationTerminal; $results.Add('RESTORED BY HAND')
    }
    $results.Add("final registry: $((Get-ItemProperty $key).DelegationConsole) / $((Get-ItemProperty $key).DelegationTerminal); class key left: $(Test-Path 'HKCU:\Software\Classes\CLSID\{82FF83CA-DBDD-49F3-8A25-9063AC0B4D06}'); state key left: $(Test-Path 'HKCU:\Software\tono-console')")
    $results
}
