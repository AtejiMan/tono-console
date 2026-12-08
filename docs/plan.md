# 콘솔 창 관리자 계획

## 소유자 결정 (2026-12-09)

- 목표: 에이전트·워커·예약 작업·백그라운드 앱이 띄운 콘솔은 대표 화면에 나오지 않는다. 모든 콘솔은 필요할 때 볼 수 있다(지금 도는 것, 이력, 띄운 쪽, 시작·종료, 지속 시간, 종료 코드, 출력). 가볍고, 평소 cmd/PowerShell 사용에 호환성 회귀가 없다.
- Rust로 직접 만든다. `shoji-labs/wmux`(MIT)는 포크나 의존성이 아니라 참고 대상이다. 코드가 큰 부분을 덮으면 출처를 밝혀 복사해 바탕으로 삼는다.
- 시험은 대표가 번쩍임을 본 컴퓨터에서 한다: **MAIN** (대표 확인, 2026-12-09).
- 화면(트레이, 목록·이력 보기)은 `tono-design` 목업을 먼저 확인받는다.
- 저장소: `tonodev/tono-console` (대표 승인, 2026-12-09). `tono-home` 명령은 계속 Go로 두고, 상주·OS 밀착 프로그램인 이것은 Rust로 만든 뒤 릴리스 실행 파일로 배포한다.

## wmux 판단: 바탕으로 삼는다

wmux 0.6.1(`c57eb0f`)의 소스를 읽고 내린 판단이다.

| 계획 항목 | wmux에 있나 |
| --- | --- |
| 넘겨받기 COM 서버, 콘솔마다 프로세스 하나(`REGCLS_SINGLEUSE`) — v2 2 | `src/handoff.rs` 있음 |
| 보여 줄 콘솔을 이전 터미널(WT)에 그대로 넘기기 — v2 6, G2 | `handoff::relay` 있음(지금은 자기 자신만 넘김) |
| 레지스트리 등록, 원래 값 백업·복원 — G7 | `src/default_host.rs` 있음 |
| 숨긴 콘솔의 화면 모델, WT 탭에서 `attach` — v2 4·6 | `server`/`snapshot`/`client` 있음 |
| 24H2 `consoleAllocationPolicy=detached`(없으면 모든 콘솔 교착), 백신 오진 대책 | `build.rs` 있음 |
| 출처별 분류(숨김/보여 줌) — v2 3 | 없음. 지금은 전부 숨김 또는 전부 보여 줌 |
| 숨긴 콘솔의 터미널 질의 응답(`ESC[6n` 등) — v2 4 | 없음 (소스에 응답 코드 없음) |
| 모든 실행의 이력(출처·시간·종료 코드·출력) | 없음. 실패한 세션만 남김 |
| 넘겨받기 밖 콘솔의 시작·종료 기록기 — v2 1 | 없음 |
| 트레이, 목록·이력 화면 | 없음 |

## 관문 결과

### G1 통과 (MAIN, 2026-12-09)

조합: `DelegationConsole` = Windows Terminal 1.25.3131 OpenConsole, `DelegationTerminal` = tono-console(`{82FF83CA-DBDD-49F3-8A25-9063AC0B4D06}`).

| 경우 | 넘겨받기 | 보이는 창 | 종료 코드 |
| --- | --- | --- | --- |
| `Start-Process cmd /c ... exit 7` | 옴 (`cmd-54476`) | 0 | 7 유지 |
| `Start-Process powershell -WindowStyle Hidden ... exit 9` (켜진 뒤 스스로 숨는 경우. conhost에서는 번쩍임) | 옴 (`powershell-69552`) | 0 | 9 유지 |
| `cmd /c echo g1-output-한글 & exit 3` | 옴 | — | 3, `capture`로 `g1-output-한글` 확인 |

창 확인 방법은 4초 동안 50 ms 간격으로 새 프로세스의 `MainWindowHandle`을 본 것이다. G3에서는 EnumWindows와 WinEvent 훅으로 더 촘촘히 잰다. 시험이 끝난 뒤 두 값은 원래 값(conhost `{B23D10C0-…}`)으로 돌아갔고, CLSID 키도 남지 않았다.

MAIN의 기본 터미널은 시험 전부터 두 값 모두 Console Host였다(누가 바꿨는지는 확인하지 못함). 그래서 MAIN에서 번쩍인 원인은 SFF에서 찾은 "WT가 숨김을 무시함"이 아니라, 콘솔이 창을 그린 뒤에 숨는 경우(`powershell -WindowStyle Hidden` 등)나 보통 창으로 띄운 콘솔이다. 둘 다 넘겨받기를 거치므로 이 방식으로 막을 수 있다.

## Sol xhigh 검토와 그 뒤 결정 (2026-12-09)

Sol xhigh(gpt-6.2-sol)의 검토 판정은 "고쳐서 진행"이었다. 대표는 복잡한 분류기 대신 단순한 규칙을 택했다(대표: "그냥 다 숨기게 하는 거 아니야?", "부작용이 없이 해야 돼"). 그래서 다음처럼 정했다.

- **규칙**: Explorer가 띄운 콘솔은 예전처럼 보인다. 시작 메뉴, Win+R, 바탕화면, 바로가기, 폴더에서 더블클릭한 경우가 여기에 든다. 처리는 이전 기본 터미널로 넘기는 것이고, MAIN에서는 conhost 창이 된다. 그 밖에 넘겨받은 콘솔은 모두 숨긴다. 최근 입력, 예약 작업 조회, 환경변수 꼬리표는 쓰지 않는다.
- Windows Terminal 앱, Orca, VS Code 터미널은 넘겨받기를 거치지 않으므로 영향이 없다.

검토에서 받아들여 고친 것은 다음과 같다.

| 검토 지적 | 고친 것 |
| --- | --- |
| 1 첫 프로그램 종료 시 콘솔을 놓아 자식이 죽음 | 참조 핸들을 시작 즉시 놓고, 출력 파이프가 닫힐 때(=콘솔의 마지막 프로그램이 끝날 때)를 세션 끝으로 본다. 수락 전에 세션 이름을 확보하고, 서버 스레드에 전달되지 않으면 거절해서 콘솔 창으로 넘긴다 |
| 2 분류 신호 불확실 | 부모가 Explorer인지만 본다. 부모는 자식보다 먼저 생성된 경우만 믿는다(PID 재사용 대비) |
| 5 반쪽 설치·원복 | 두 번째 값 쓰기에 실패하면 첫 값을 되돌린다. 원복은 값마다 "아직 우리가 쓴 값인지"를 보고 판단하며, 없던 값은 없는 상태로 되돌린다. 매니페스트를 넣지 못하면 빌드를 실패시킨다 |
| 6 실패 세션 상주 | 세션을 상주시켜 남기지 않는다. 모든 실행을 이력에 남긴다(`history.jsonl`, 출력은 세션당 4 MiB, 전체 512 MiB까지. 둘 다 임시로 정한 기본값) |
| 8 라이선스 | 배포 묶음에 `LICENSE-wmux`, `NOTICE.md`를 넣는다(배포 시점에 반영) |

## 부작용 시나리오 (MAIN, 2026-12-09, `tests/scenarios.ps1`)

창은 WinEvent 훅(`EVENT_OBJECT_SHOW`, 최상위 창)으로 잡았다. 시험은 매번 `finally`에서 원래 설정으로 되돌렸다.

| # | 시나리오 | 결과 |
| --- | --- | --- |
| S1 | 에이전트식 실행(`Start-Process cmd /c … exit 7`) | 창 0, 종료 코드 7, 출력 저장 |
| S2 | 부모가 바로 끝나고 자식이 콘솔을 이어 씀 | 자식이 끝까지 실행됨(수정 전에는 죽음), 세션은 자식이 끝날 때 닫힘 |
| S3 | Explorer로 `.bat` 실행 | conhost 창이 보이고 실행됨, 이력에 `shown` |
| S4 | 입력 대기(`set /p`) | `ls`에 보이고, `send`로 답하면 진행 |
| S5 | `powershell -WindowStyle Hidden` | 창 0, 종료 코드 9 |
| S6 | 출력 약 6 MB | 막힘 없이 끝남, 4 MiB에서 저장 중단 표시 |
| S7 | 동시 20개 | 20/20 종료 코드 정상, 창 0 |
| S8 | 콘솔 하나 시작 비용 | 149–194 ms (conhost 97 ms) |
| S9 | 한글 출력(UTF-8) | 저장됨 |
| S10 | `kill` | 자식까지 끝나고 이력에 종료 기록 |
| S11 | 서버 실행 파일이 없을 때 | conhost 창으로 돌아가 프로그램은 정상 실행(창은 보임) |
| S12 | 시험 뒤 남은 서버 | 0 |
| S13 | 다른 프로그램이 값을 바꾼 뒤 원복 | 우리가 쓴 값만 되돌림, 키 잔여 없음 |
| S14 | 켜 둔 동안 이 에이전트 세션(Claude Code)이 실행한 git·cmd·go | 넘겨받기 0건. 평소 에이전트 명령에는 지연이 없다 |

`disable`해도 이미 숨겨서 돌던 세션은 끝까지 돈다.

## 남은 위험

- 숨긴 프로그램이 키보드 입력을 기다리면 아무도 모른 채 기다린다. `tono-console ls`에는 보인다. 알림은 트레이와 함께 만든다.
- Explorer가 아닌 GUI 앱(파일 관리자, 게임 런처 등)에서 대표가 직접 연 콘솔도 숨는다. `history`에 남고 `attach`로 열 수 있다. 실제로 생기면 예외로 추가한다.
- 넘겨받는 콘솔은 하나당 약 50–100 ms 늦게 시작한다.
- 관리자 권한 콘솔, `start /min`, `conhost.exe` 직접 실행은 넘겨받기 밖이라 지금처럼 보인다.
- Windows Terminal 업데이트로 인터페이스가 바뀌면 지금처럼 창이 보이는 상태로 돌아간다(S11과 같은 경로).

## 다음

1. 트레이·목록 화면 목업(`tono-design`)과 입력 대기 알림.
2. 배포: 릴리스 실행 파일(`LICENSE-wmux`, `NOTICE.md` 동봉)을 tono-home `agents/releases.json`으로 설치. 실행 중인 파일은 옆으로 옮기고 교체한다.

---

# 계획 v2 (SFF 세션에서 넘겨받은 원문, 2026-12-09)

## SFF에서 확인한 사실

- SFF의 기본 터미널은 "Windows가 결정"(= Windows Terminal 1.25)이었다. WT에서는 `-WindowStyle Hidden`과 `ShowWindow(SW_HIDE)`가 무시된다(microsoft/terminal #12464, #15311). SFF만 `HKCU\Console\%%Startup`의 두 값을 Console Host로 바꿨다. 바꾼 뒤 시험: `Start-Process cmd -WindowStyle Hidden`은 창 0, `powershell -WindowStyle Hidden`(스스로 숨김)은 창이 떴다 사라짐.
- SFF 세션의 git/gh/tono-home/go build/go test 명령을 창 감시기 아래서 다시 돌렸을 때 새 창은 0개였다. 대표가 본 번쩍임의 출처는 찾지 못했다.
- microsoft/terminal 소스 확인: `src/server/IoDispatchers.cpp` `_shouldAttemptHandoff`는 비대화형 세션, `CREATE_NO_WINDOW`, `STARTF_USESHOWWINDOW`와 `SW_HIDE`/최소화 계열이면 false다. `src/host/PtySignalInputThread.cpp` `_Shutdown` → `SendCloseEvent`: 화면 쪽이 죽으면 그 콘솔 클라이언트가 닫힌다.
- Neon high(Antigravity gemini-4-neon high)가 v1을 검토했고, 그 내용을 v2에 반영했다.

## v2 변경 (Neon high 검토 반영, 핵심 주장은 원문 대조 확인)

1. **숨김·최소화로 띄운 콘솔은 넘겨받기가 오지 않는다** (`_shouldAttemptHandoff`). 이들은 원래 화면에 안 뜨므로(최소화는 작업표시줄에 뜸) 차단 대상이 아니다. 이력은 가벼운 **프로세스 시작·종료 기록기**(출처·시간·종료 코드, 출력 없음)로 따로 남긴다. `wShowWindow==SW_HIDE` 분류 규칙은 삭제.
2. **콘솔마다 작은 프로세스 하나** (`REGCLS_SINGLEUSE`, GUI 서브시스템). 화면 쪽이 죽으면 그 콘솔의 프로그램도 끝나므로, 하나가 죽어도 그 콘솔 하나만 영향받게 한다. 업데이트 때 기존 콘솔은 옛 프로세스로 계속 돈다.
3. **분류 규칙 교체**:
   1. 숨김 꼬리표 → 숨김. 꼬리표는 세 가지다.
      - 에이전트·워커·예약 작업 환경에 넣는 환경변수(클라이언트 프로세스에서 읽음, 중간 부모가 죽어도 유지)
      - 명령줄의 `powershell/pwsh -WindowStyle Hidden`
      - 실행 중 예약 작업 API 대조
   2. 직계 부모가 탐색기·시작 메뉴·검색·등록한 런처 → 보여 줌.
   3. 나머지는 대표가 지금 쓰는 앱이 최근 입력 직후 띄운 것만 보여 주고, 그 밖은 숨김.

   숨긴 것은 트레이나 단축키 한 번으로 바로 꺼내 볼 수 있다(오판 복구).
4. **숨김 콘솔에 화면 모델과 질의 응답기**: 커서 위치 등을 묻는 프로그램(PowerShell PSReadLine, TUI)이 멈추지 않게 답한다. 나중에 열어도 현재 화면이 그대로 보인다.
5. **수명**: 클라이언트 하나가 아니라 콘솔 세션 전체(서버 핸들·출력 파이프 종료)를 보고 닫는다. 배치가 먼저 끝나도 자식이 살아 있으면 유지한다.
6. **보기 앱**: 실시간 열기는 Windows Terminal 새 탭에서 `attach`(한글 입력·글꼴·복사를 WT 것 그대로 씀). 목록·이력은 열 때만 뜨는 가벼운 화면. 평소 상주는 트레이 하나.
7. **업데이트 취약점**: `ITerminalHandoff3`는 WT 패키지 내부 계약이고 하위 버전 대체가 없다. WT 업데이트로 바뀌면 우리 것은 안 불리고 Windows가 기본 콘솔 창으로 돌아간다(망가지지는 않지만 창이 다시 보임). 자가 시험이 감지하면 알린다.
8. **Windows·WT 설정 화면과 충돌**: 설정 화면은 우리 조합을 "Windows가 결정"으로 보여 주고, WT 설정에서 기본 터미널을 건드리면 덮어써진다. 자가 시험이 감지하고 복구한다.
9. **참고 구현**: `shoji-labs/wmux` → 위 판단에 따라 바탕으로 삼음.
10. **관문 보강**:
    - G1: 콜드 스타트, 동시 20개
    - G2: WT 꺼짐/켜짐 전달, Ctrl+C, 부모 먼저 종료
    - G3: 넘겨받기 대상과 OS 우회 대상 분리 측정, `start /min`, `AllocConsole`, 포커스 탈취
    - G4: PSReadLine·TUI 질의 무지연, 나중에 열었을 때 화면 정상
    - G5: 서버 멈춤 시 시간 초과 폴백, 한 콘솔 강제 종료 시 다른 콘솔 생존
    - G6: p95/p99 지연
    - G7: 원래 값 복원, 잔여 키 정리

**여전히 못 막는 것**: 관리자 권한 콘솔, `start /min`(작업표시줄), `conhost.exe`를 직접 부르는 실행. 이 셋은 넘겨받기 밖이라 화면에 나온다. 앞의 두 개는 우리 도구에서 발생원(관리자 예약 작업, 최소화 실행)을 없애는 것으로 줄인다.

## v1에서 유지되는 내용

### 근거가 되는 Windows 구조

- Windows 11의 기본 터미널(default terminal handoff): 콘솔 프로그램이 창을 만들려는 순간 받은편지함 `conhost.exe`가 `HKCU\Console\%%Startup`의 두 값을 본다.
  - `DelegationConsole`: 콘솔 API 서버(`IConsoleHandoff`). WT에서는 `OpenConsole.exe`.
  - `DelegationTerminal`: 화면(`ITerminalHandoff`/`2`/`3`).
  - 출처: microsoft/terminal `doc/specs/#492 - Default Terminal/spec.md`, `src/host/proxy/ITerminalHandoff.idl`.
- `ITerminalHandoff3::EstablishPtyHandoff`가 넘기는 것: 입출력·signal 파이프, 참조 핸들, 서버 프로세스 핸들, 클라이언트 프로세스 핸들, `TERMINAL_STARTUP_INFO`(제목, 위치·크기, `dwFlags`, `wShowWindow`).
- 넘겨받기가 실패하면 기본 conhost 창으로 돌아간다(spec 135, 168행).
- 관리자 권한 세션은 넘겨받기를 할 수 없다(microsoft/terminal #13392).

### 설계 요지

- 콘솔 API 쪽(`DelegationConsole`)은 Microsoft의 OpenConsole을 그대로 쓴다. 우리는 화면 쪽(`DelegationTerminal`)만 맡는다.
- 숨김 경로에서는 출력 파이프를 항상 비운다(안 비우면 클라이언트가 멈춤). 출력은 세션별로 크기 상한(세션당 4 MB, 전체 1 GB, 오래된 것부터 삭제)을 두고 보관한다.
- 기록 항목: id, 시작·끝 시각, 지속 시간, exe·명령줄·PID, 부모 사슬, 출처 분류, 표시/숨김과 그 이유, 종료 코드, 출력 파일.
- 안전 장치: 되돌리기 명령 하나(설치 전 값 복원). 서버가 실패하면 기본 콘솔 창으로 돌아간다. WT 업데이트 뒤에는 자가 시험을 돌린다.

### 범위 밖

- 관리자 권한 콘솔: 기본 콘솔 창으로 뜬다.
- 콘솔이 아닌 일반 프로그램 창: 별도 과제.
- Orca·VS Code 터미널: 자체 ConPTY라 넘겨받기를 거치지 않는다.
- 이미 있는 콘솔을 물려받는 자식: 새 창이 아니므로 대상이 아니다.

### 관문 표 (v1)

| # | 증명 | 측정 |
| --- | --- | --- |
| G1 | 넘겨받기가 우리에게 온다 | 넘겨받기 로그, 클라이언트 PID |
| G2 | 보여 줌 경로가 WT와 같다 | 호환성 묶음을 WT 기본 상태와 비교, 차이 0 |
| G3 | 숨김 경로에서 화면에 0개 | 방법 10여 종 × 20회, 창 감시기(EnumWindows 50 ms + WinEvent 훅)로 새 창 0, 종료 코드 동일, 출력 기록 |
| G4 | 멈추지 않는다 | 출력 100 MB 완주, `pause`·`set /p`는 입력 대기로 표시되고 보기 앱에서 입력하면 진행 |
| G5 | 실패해도 망가지지 않는다 | 서버 강제 종료 상태에서 새 콘솔이 기본 창으로 작동, 숨김 클라이언트에 생기는 일 기록 |
| G6 | 가볍다 | 시작 지연 증가량(100회 중앙값), 상주 메모리, 유휴 CPU |
| G7 | 되돌리기 | 설치 전 값과 같고 G2 묶음이 원래대로 |

호환성 묶음: cmd 내장 명령, `chcp 65001`/`949` 한글 입출력, 색·커서 이동(ANSI·레거시 API), 전체 화면 콘솔 앱, `choice`/`timeout`/`pause`, Ctrl+C·Ctrl+Break, 창 크기 변경, 마우스 입력, 배치 파일 더블클릭, 탐색기 주소창 `cmd`, 실행 창 `cmd`, 바로가기 실행, 긴 출력, 비ASCII 경로.

### 위험

1. 넘겨받기 인터페이스는 공식 문서가 아니다. → 자가 시험과 자동 되돌리기.
2. 분류 오판으로 대표가 연 콘솔이 숨으면 "평소 되던 게 안 됨"이 된다. → 트레이 알림과 한 번에 열기, 이력으로 규칙 교정.
3. 우리 서버가 죽으면 숨김으로 돌던 프로그램이 같이 끝난다(G5에서 측정).
4. ~~WT OpenConsole과 우리 terminal을 섞는 조합이 되는지 미확인~~ → G1에서 확인.
5. 보여 줌 경로에서 WT에 그대로 넘기는 것이 되는지 미확인(G2). wmux는 자기 viewer로 이 경로를 쓰고 있다.
