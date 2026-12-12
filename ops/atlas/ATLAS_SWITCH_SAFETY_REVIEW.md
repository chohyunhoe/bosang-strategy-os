# ATLAS 운영 전환 전 안전성 검증 — 서버 종료·자동 원복 (2026-12-12)

상태: **CHAT_ANALYSIS_COMPLETE / LOCAL_ACCESS_PENDING** — 운영 전환(-Apply) 진행 보류 권고

> **이 문서와 커밋 5d26f84의 지위**: ThinkPad 접근 불가 상태에서 원격 V1 코드만으로 작성한 **참고자료**다.
> 로컬 ATLAS 원본(브랜치 `feat/lkp-atlas-layout-20261211`, 릴리스 `20261212-e5e6ff4`)이 우선하며,
> 이 커밋을 로컬 최신본에 무조건 병합하지 않는다. 전환 스크립트 수정과 Windows 실측은 로컬 원본 확보 후에만 진행한다.

## 1. 확인 범위와 한계

| 대상 | 상태 | 근거 |
|---|---|---|
| ThinkPad(hhjo-ThinkPad) 원격 폴더 | **접근 불가** | Remote Control 목록에는 있으나 클라우드 세션에 제공되지 않음(`not_available`) |
| 브랜치 `feat/lkp-atlas-layout-20261211` | **원격에 없음** | `origin`에 해당 ref 없음 |
| 커밋 e5e6ff4·85ebdf7·8e699a7·1585e23·716aaf9·b911436·91841b0 | **원격에 없음** | GitHub API `No commit found` |
| `switch_atlas_release.ps1`, `docs/ATLAS_OPS_RUNBOOK.md` | **원격에 없음** | 전체 원격 브랜치 트리 검색 결과 0건 |
| 릴리스 `20261212-e5e6ff4` | LOCAL_ACCESS_PENDING | ThinkPad 로컬 경로 |
| `scripts/field_server.js`, `consult_store.js`, `consult_db.js` | **확인(V1 기준)** | `origin/claude/bso-v1-official-release-wcw5jw`(90a5829, 원격 최신본) |

따라서 아래 실측은 **원격 V1 서버 코드** 기준이다. ATLAS 커밋(e5e6ff4 등)이 서버 오류 처리를 바꿨으므로, 같은 결론이 릴리스에도 성립하는지는 §5의 Windows 실기 스크립트로 확인해야 한다. 전환 스크립트는 원격에 없어 코드를 직접 검토하지 못했고, 재구성하지 않았다.

## 2. 정상 종료 검증

### 2.1 서버 코드 구조(V1, 확인)

- 종료 핸들러: `process.once('SIGINT'|'SIGTERM', stop)` → 변경분이 있으면 `stop` 백업 → `store.close()`(lock 파일 삭제) → `exit(0)`.
- DB: SQLite `journal_mode=WAL`, `synchronous=FULL`, 저장은 `BEGIN IMMEDIATE … COMMIT`.
- 서버 시작 시 `<db>.lock`에 PID를 **무조건 덮어씀** → 잔존 lock이 재기동을 막지 않는다.
- 공공데이터 조회 시 `execFile(python, worker)` **하위 프로세스**를 띄운다.

### 2.2 Windows 신호 동작(공식 문서, Node v24 `process.md`)

- "`'SIGTERM'` is not supported on Windows, it can be listened on."
- "Sending `SIGINT`, `SIGTERM`, and `SIGKILL` will cause the unconditional termination of the target process."
- `Stop-Process`(‑Force 유무 무관)는 내부적으로 .NET `Process.Kill()`(TerminateProcess)을 호출한다(PowerShell 구현 기준, T1로 실기 확인 대상).

→ **추론**: Windows에서 외부 프로세스(전환 스크립트)가 보낼 수 있는 어떤 종료 방식으로도 위 `stop` 핸들러는 실행되지 않는다. 이 추론은 §5 스크립트 T2a·T2b로 실기 확인한다(미확인).

### 2.3 실측(Linux 컨테이너, V1 실제 코드, 임시 포트 47310~47351, 임시 DB, 각 3건 저장 후 종료)

`node ops/atlas/shutdown_probe.js --src <V1 소스>` 결과:

| 종료 방식 | stop 백업 | lock 잔존 | 무결성 | 건수 | 같은 DB 재기동 | 강제종료 후 CLI 백업 |
|---|---|---|---|---|---|---|
| SIGTERM | 생성 | 없음 | ok | 3/3 | 성공 | — |
| SIGINT | 생성 | 없음 | ok | 3/3 | 성공 | — |
| 강제(SIGKILL ≈ Windows TerminateProcess) | **없음** | **남음** | ok | 3/3 | 성공 | 성공(3건, 무결성 ok) |

### 2.4 판정

| 항목 | 판정 |
|---|---|
| 1. SIGTERM 처리 여부 | 처리함(V1). ATLAS 릴리스 코드는 LOCAL_ACCESS_PENDING |
| 2. Windows에서 정상 종료 보장 | **보장 안 됨**(문서 근거·실기 미확인). `Stop-Process -Force`는 핸들러를 건너뜀 |
| 3. SQLite 종료·마지막 백업 | 커밋된 기록은 보존(WAL+FULL, 실측). **마지막 stop 백업은 생성되지 않음** → 직전 자동백업 이후 변경분이 백업 파일에 없음 |
| 4. 실패 시 안전한 강제 종료 | 가능. 단 **중단 전** 일관된 백업이 선행돼야 함(§3) |
| 5. 하위 프로세스 잔존 | `Stop-Process`는 부모만 종료 → 조회 중이던 Python 워커가 남을 수 있음. **트리 종료(`taskkill /T /F`) 필요** |

## 3. 권장 전환 절차 — 중단 전 백업 우선, 종료는 강제 종료임을 명시

Windows에서는 외부에서 정상 종료(종료 핸들러 실행)를 유도할 수단이 확인되지 않았다. 아래 2단계의 `taskkill /T /F`는 **정상 종료가 아니라 강제 종료**다. 데이터 보호는 종료 방식이 아니라 **중단 전 백업**으로 확보한다.

1. **중단 전 일관된 백업(필수, 1차 보호)**: 서버 가동 중에 상담 DB를 SQLite `VACUUM INTO` 스냅샷으로 백업하고 `PRAGMA integrity_check = ok`와 건수를 확인한다. V1 기준 수단은 이전 릴리스의 `consult_db.js backup --db <운영 DB>`(서버와 별개 연결, `lock: false`) 또는 서버의 `POST /__field/records/backup`이며, 둘 다 `VACUUM INTO` 후 무결성 검사를 한다(V1 코드 확인). 백업 실패 시 **전환 중단**(서버를 멈추지 않는다). 주의: 백업 보존 개수 30개 초과분은 오래된 순으로 삭제되므로, 전환용 백업은 별도 폴더에 복사해 보존한다. ATLAS 릴리스에서 같은 수단이 유지되는지는 LOCAL_ACCESS_PENDING.
2. **대상 검증 후 강제 종료**: 포트의 LISTEN 소유 PID의 `CommandLine`에 `<예상 릴리스>\scripts\field_server.js`와 `--port <포트>`가 모두 있을 때만 `taskkill /PID <pid> /T /F`(하위 프로세스 포함 **강제 종료**). 아니면 중단. 이름(`node`)으로 찾아 죽이지 않는다.
3. 프로세스 소멸과 포트 해제를 시간 제한 안에 확인. 초과 시 중단.
4. **중단 후 백업(추가 보호 수단)**: 1단계와 종료 사이에 들어온 저장분을 위해 멈춘 DB를 한 번 더 백업·검증한다. 1단계를 대체하지 않는다.
5. 새 버전 기동 → 헬스체크. 실패 시 R3에 따라 원복.

참조 구현 `verify_atlas_stop_windows.ps1`의 `Stop-AtlasServerSafely`는 위 2~4단계(강제 종료 + 중단 후 백업)만 다루며, 1단계(중단 전 백업)는 포함하지 않는다. 로컬 원본 확보 후 전환 스크립트에 1단계를 먼저 반영한다.

추가 요구사항(전환 스크립트 원본 확인 후 적용):

- R1 서버는 `field_server.js` **절대경로**와 명시적 `--port`로 띄운다(1번 검증 전제).
- R2 `current.txt`/`previous.txt`는 헬스체크 통과 **후**에만, 임시 파일 작성 → `Move-Item -Force`로 교체한다.
- R3 헬스체크 실패 범주에 `MISCONFIGURED`(716aaf9)와 비정상 응답을 포함하고, 실패 시 1~4단계로 새 버전을 멈춘 뒤 이전 버전 재기동 → 재헬스체크.
- R4 같은 명령 재실행 시 `current.txt`가 대상과 같고 헬스체크가 정상이면 아무것도 하지 않는다.
- R5 운영 포트(4200·4210)와 운영 DB 경로는 인자로만 받고, 시험 실행은 다른 포트·StateDir를 강제한다.

## 4. 자동 원복 검증(요청 시나리오 8개)

전환 스크립트가 원격에 없어 **8개 전부 LOCAL_ACCESS_PENDING**. 가짜 구현으로 대체하지 않았다. ThinkPad 접속 시 실제 `switch_atlas_release.ps1`을 임시 포트·임시 `atlas-ops` 복제 폴더·시험 DB로 실행해 다음을 확인한다.

| # | 시나리오 | 통과 조건 |
|---|---|---|
| 1 | 정상 전환 | 새 버전 헬스 OK, current=새, previous=이전, 시험 DB 건수 불변, 오프라인 백업 1개 증가 |
| 2 | 새 버전 기동 실패(예: 존재하지 않는 페이지) | 이전 버전 재기동·헬스 OK, current/previous 불변 |
| 3 | 새 버전 비정상 응답(예: 인증 설정 누락 → MISCONFIGURED) | 2와 동일 |
| 4 | 원복 시 이전 서버 재기동 | 이전 버전 PID 새로 생성, 같은 DB, 건수 불변 |
| 5 | current/previous 일치 | 각 실패 단계 후 파일 내용이 실제 실행 중 버전과 일치 |
| 6 | 시험 DB 무결성 | 모든 시나리오 후 `integrity_check=ok`, 건수 불변 |
| 7 | 다른 프로세스 보호 | 같은 포트를 다른 경로 node가 점유하면 종료 거부, 그 프로세스 생존 |
| 8 | 재실행 안전성 | 1 직후 같은 명령 재실행 시 무변경(no-op) |

## 5. ThinkPad 복귀 시 실행 순서

1. **로컬 ATLAS 원본 우선 확인**: 브랜치 `feat/lkp-atlas-layout-20261211`·커밋 7개·`switch_atlas_release.ps1`·`docs/ATLAS_OPS_RUNBOOK.md`·릴리스 폴더의 실제 상태와 미커밋 변경을 확인한다. 이 문서(5d26f84)는 참고만 하고 무조건 병합하지 않는다.
2. **Windows 실측(임시 포트 47910~47941, `%TEMP%` 시험 DB만 사용 — 실제 상담 DB·운영 서버 미변경)**:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File ops\atlas\verify_atlas_stop_windows.ps1 `
     -ReleaseDir C:\Users\chohy\BSO-local\atlas-ops\releases\20261212-e5e6ff4
   ```
   기대: T1·T2a·T2b에서 `stop_backup=false`(= Windows에서 외부 정상 종료 불가 확인), T3 `safe_stop=OK`, T4 `refused=true`. T2에서 `stop_backup=true`가 나오면 §2.2 추론이 틀린 것이므로 실측을 우선한다. 스크립트가 로컬 릴리스 코드와 맞지 않으면 로컬 원본 기준으로 고친다.
3. 로컬 원본 기준으로 `switch_atlas_release.ps1`에 §3(중단 전 백업 우선)과 R1~R5 반영 → §4 시나리오를 임시 포트·임시 폴더·시험 DB로 실행 → 런북 정정.
4. 로컬 ATLAS 브랜치의 원격 push는 **사용자 승인 후에만**.
5. 모두 통과 후 사용자 승인 하에 운영 전환.

## 6. 운영 전환 판단

**현재는 진행 보류.** 커밋된 기록은 강제 종료에도 보존됐다(V1 실측). 그러나 ① 현재 절차에 중단 전 일관된 백업 단계가 확인되지 않음(강제 종료 시 종료 백업 누락), ② 하위 프로세스 잔존 가능성, ③ 원복 경로 8개가 한 번도 확인되지 않았다는 점에서, 운영 전환 전 §5의 1~3단계가 필요하다.
