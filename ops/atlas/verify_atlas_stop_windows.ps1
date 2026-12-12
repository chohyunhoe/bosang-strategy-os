# ATLAS 운영 전환 전 Windows 실기 검증 — 서버 종료 방식과 상담 DB 영향 (LOCAL_ACCESS_PENDING 해소용)
# 운영 서버(4190·4200·4210), 운영 DB, Tailscale, 자동 시작 작업은 건드리지 않는다.
# 릴리스 폴더는 읽기 전용으로 사용하고, 시험 DB·StateDir은 %TEMP% 아래 새 폴더에 만든 뒤 지운다(-Keep 시 보존).
#
# 사용(ThinkPad, 일반 PowerShell):
#   powershell -NoProfile -ExecutionPolicy Bypass -File ops\atlas\verify_atlas_stop_windows.ps1 `
#     -ReleaseDir C:\Users\chohy\BSO-local\atlas-ops\releases\20261212-e5e6ff4
#
# 확인 항목
#   T1 현재 전환 방식(Stop-Process -Force): stop 백업 생성 여부, lock 잔존, 무결성, 건수, 같은 DB 재기동
#   T2 외부 "정상 종료" 시도(taskkill 비강제, node process.kill SIGTERM): Windows에서 종료 핸들러가 실제로 도는지
#   T3 Stop-AtlasServerSafely: 대상 PID 검증 → 트리 강제 종료(taskkill /T /F, 정상 종료 아님) → 포트 해제 확인 → 중단 후 CLI 백업(추가 보호)
#      ※ 운영 전환에서는 이 함수 호출 '전'에 서버 가동 중 일관된 백업(VACUUM INTO)·무결성 확인이 반드시 선행돼야 한다(이 스크립트 범위 밖).
#   T4 다른 node 프로세스 보호: 명령줄이 다른 node 프로세스는 종료 대상에서 거부되는지
param(
  [Parameter(Mandatory = $true)][string]$ReleaseDir,
  [int]$BasePort = 47910,
  [string]$Node = 'node',
  [switch]$Keep
)
$ErrorActionPreference = 'Stop'
$Forbidden = @(4190, 4200, 4210)

$ReleaseDir = [System.IO.Path]::GetFullPath($ReleaseDir)
$Server = Join-Path (Join-Path $ReleaseDir 'scripts') 'field_server.js'
$Cli = Join-Path (Join-Path $ReleaseDir 'scripts') 'consult_db.js'
foreach ($f in @($Server, $Cli)) { if (-not (Test-Path $f)) { throw "릴리스에 없음: $f" } }

function Test-PortListening([int]$Port) {
  [bool](Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
}
function Assert-TestPort([int]$Port) {
  if ($Forbidden -contains $Port) { throw "운영 포트 사용 금지: $Port" }
  if (Test-PortListening $Port) { throw "이미 사용 중인 포트: $Port — -BasePort를 바꿔 다시 실행" }
}

function New-TrialDir([string]$Name) {
  $d = Join-Path $env:TEMP ("atlas-stop-$Name-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
  New-Item -ItemType Directory -Path $d | Out-Null
  Set-Content -Path (Join-Path $d 'p.html') -Value '<!doctype html><title>probe</title>' -Encoding UTF8
  Set-Content -Path (Join-Path $d '.env') -Value '' -Encoding UTF8
  $d
}

function Start-TrialServer([string]$Dir, [int]$Port) {
  Assert-TestPort $Port
  $prev = $env:BSO_FIELD_STATE_DIR
  $env:BSO_FIELD_STATE_DIR = $Dir
  try {
    $argList = @("`"$Server`"", '--page', "`"$(Join-Path $Dir 'p.html')`"", '--port', "$Port", '--env', "`"$(Join-Path $Dir '.env')`"", '--db', "`"$(Join-Path $Dir 'consult-records.sqlite')`"")
    $sp = @{ FilePath = $Node; ArgumentList = $argList; WorkingDirectory = $ReleaseDir; PassThru = $true
      RedirectStandardOutput = (Join-Path $Dir 'server.log'); RedirectStandardError = (Join-Path $Dir 'server.err') }
    if ($PSVersionTable.PSEdition -eq 'Desktop' -or $IsWindows) { $sp.WindowStyle = 'Hidden' }
    $p = Start-Process @sp
    $script:Started += $p
  } finally { $env:BSO_FIELD_STATE_DIR = $prev }
  for ($i = 0; $i -lt 80; $i++) {
    try { Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$Port/__field/records" -TimeoutSec 2 | Out-Null; return $p } catch {
      if ($_.Exception.Response) { return $p } }
    if ($p.HasExited) { break }
    Start-Sleep -Milliseconds 150
  }
  if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force }
  throw "시험 서버 기동 실패(포트 $Port). 로그: $(Join-Path $Dir server.err)"
}

function Save-TrialRecords([int]$Port) {
  $ok = 0
  foreach ($n in 1..3) {
    $body = @{ base_rev = 0; record = @{ consulted_at = '2026-12-12T10:00:00+09:00'; project = 'PROBE'; common_memo = "probe $n"; parcels = @(@{ jibun = "$n" }) } } | ConvertTo-Json -Depth 5
    $r = Invoke-RestMethod -Method Put -Uri "http://127.0.0.1:$Port/__field/records/C-20261212-10000$n-probe$n" -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body))
    if ($r.ok) { $ok++ }
  }
  $ok
}

function Get-DbFacts([string]$File) {
  $js = "const s=require('node:sqlite');const d=new s.DatabaseSync(process.argv[1],{readOnly:true});console.log(JSON.stringify({integrity:Object.values(d.prepare('PRAGMA integrity_check').get())[0],records:d.prepare('SELECT count(*) n FROM consult_records').get().n}));d.close();"
  (& $Node -e $js $File 2>$null) | ConvertFrom-Json
}

# ── 강제 종료 절차 참조 구현(로컬 원본 확보 후 전환 스크립트 반영 검토) ─────────────────────────────────────────────
# Windows에는 외부에서 node 종료 핸들러(SIGTERM)를 실행시킬 신호가 없다(Node 문서: SIGTERM 미지원,
# process.kill SIGINT/SIGTERM은 무조건 종료 — Windows 실측 대기).
# 이 함수는 정상 종료가 아니라 "대상 검증 → 트리 강제 종료 → 포트 해제 확인 → 중단 후 백업(추가 보호)"이다.
# 1차 데이터 보호는 호출 전 서버 가동 중 일관된 백업으로 확보해야 하며, 이 함수가 그것을 대체하지 않는다.
function Stop-AtlasServerSafely {
  param(
    [Parameter(Mandatory = $true)][int]$Port,
    [Parameter(Mandatory = $true)][string]$ExpectedDir,   # 이 경로의 field_server.js 로 뜬 프로세스만 종료
    [Parameter(Mandatory = $true)][string]$DbFile,
    [Parameter(Mandatory = $true)][string]$CliPath,
    [int]$TimeoutSec = 15
  )
  $conn = Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $conn) { return [pscustomobject]@{ ok = $true; stopped = $false; reason = 'NOT_RUNNING'; backup = $null } }
  $procId = $conn.OwningProcess
  $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$procId"
  $cmd = [string]$proc.CommandLine
  $expectedServer = [regex]::Escape((Join-Path (Join-Path $ExpectedDir 'scripts') 'field_server.js'))
  if ($proc.Name -notmatch '^node(\.exe)?$' -or $cmd -notmatch $expectedServer -or $cmd -notmatch "--port`"?\s+`"?$Port\b") {
    return [pscustomobject]@{ ok = $false; stopped = $false; reason = 'PID_NOT_EXPECTED_SERVER'; pid = $procId; backup = $null }
  }
  $children = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$procId" | Select-Object -ExpandProperty ProcessId)
  & taskkill.exe /PID $procId /T /F | Out-Null
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Process -Id $procId -ErrorAction SilentlyContinue) -or (Test-PortListening $Port)) {
    if ((Get-Date) -gt $deadline) { return [pscustomobject]@{ ok = $false; stopped = $false; reason = 'STOP_TIMEOUT'; pid = $procId; backup = $null } }
    Start-Sleep -Milliseconds 200
  }
  $leftover = @($children | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
  $prev = $env:BSO_FIELD_STATE_DIR
  $env:BSO_FIELD_STATE_DIR = Split-Path -Parent $DbFile
  try { $out = & $Node $CliPath backup --db $DbFile 2>$null; $code = $LASTEXITCODE } finally { $env:BSO_FIELD_STATE_DIR = $prev }
  $b = $null; try { $b = ($out -join "`n") | ConvertFrom-Json } catch { }
  [pscustomobject]@{ ok = ($code -eq 0 -and $b -and $b.ok -and $leftover.Count -eq 0); stopped = $true; pid = $procId; children = $children.Count; leftover_children = $leftover.Count
    reason = $(if ($leftover.Count) { 'CHILD_LEFT' } elseif ($code -ne 0) { 'OFFLINE_BACKUP_FAILED' } else { 'OK' }); backup = $b }
}

function Get-TrialResult([string]$Name, [string]$Dir, [int]$Saved, [int]$Port) {
  $db = Join-Path $Dir 'consult-records.sqlite'
  $backups = @(Get-ChildItem -Path (Join-Path $Dir 'backups') -Filter '*.sqlite' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
  $facts = Get-DbFacts $db
  $log = (Get-Content (Join-Path $Dir 'server.log') -Raw -ErrorAction SilentlyContinue)
  $r = [ordered]@{ name = $Name; saved = $Saved; stop_backup = [bool]($backups -match '-stop\.sqlite$'); stop_log_line = [bool]($log -match 'stop backup')
    lock_left = (Test-Path "$db.lock"); integrity = $facts.integrity; records = $facts.records }
  $p2 = Start-TrialServer $Dir ($Port + 1); $r.restart_same_db = $true
  Stop-Process -Id $p2.Id -Force; [void]$p2.WaitForExit(10000)
  [pscustomobject]$r
}

$script:Started = @()
$results = @(); $dirs = @()
try {
  # T1 현재 방식: Stop-Process -Force
  $d = New-TrialDir 't1'; $dirs += $d; $port = $BasePort
  $p = Start-TrialServer $d $port; $saved = Save-TrialRecords $port
  Stop-Process -Id $p.Id -Force; [void]$p.WaitForExit(10000)
  $results += Get-TrialResult 'T1_stop_process_force' $d $saved $port

  # T2a taskkill(비강제) — 콘솔 앱은 거부되는 것이 일반적. 거부되면 강제로 정리하고 결과에 기록.
  $d = New-TrialDir 't2a'; $dirs += $d; $port = $BasePort + 10
  $p = Start-TrialServer $d $port; $saved = Save-TrialRecords $port
  $tk = (& taskkill.exe /PID $p.Id 2>&1) -join ' '
  if (-not $p.WaitForExit(8000)) { Stop-Process -Id $p.Id -Force; [void]$p.WaitForExit(10000); $tkNote = 'NOT_STOPPED_BY_TASKKILL(forced cleanup)' } else { $tkNote = 'STOPPED' }
  $r = Get-TrialResult 'T2a_taskkill_no_force' $d $saved $port; $r | Add-Member taskkill_note $tkNote; $r | Add-Member taskkill_out $tk; $results += $r

  # T2b node process.kill(pid,'SIGTERM') — Windows 실제 동작 확인
  $d = New-TrialDir 't2b'; $dirs += $d; $port = $BasePort + 20
  $p = Start-TrialServer $d $port; $saved = Save-TrialRecords $port
  & $Node -e "process.kill(Number(process.argv[1]),'SIGTERM')" $p.Id
  if (-not $p.WaitForExit(8000)) { Stop-Process -Id $p.Id -Force; [void]$p.WaitForExit(10000) }
  $results += Get-TrialResult 'T2b_node_kill_sigterm' $d $saved $port

  # T4 다른 node 프로세스 보호: 시험 포트를 다른 경로의 서버가 점유하면 거부해야 함
  $d = New-TrialDir 't3'; $dirs += $d; $port = $BasePort + 30
  $p = Start-TrialServer $d $port; $saved = Save-TrialRecords $port
  $guard = Stop-AtlasServerSafely -Port $port -ExpectedDir (Join-Path $env:TEMP 'not-this-release') -DbFile (Join-Path $d 'consult-records.sqlite') -CliPath $Cli
  $alive = [bool](Get-Process -Id $p.Id -ErrorAction SilentlyContinue)
  $results += [pscustomobject]@{ name = 'T4_protect_other_process'; refused = (-not $guard.ok -and $guard.reason -eq 'PID_NOT_EXPECTED_SERVER'); target_still_alive = $alive }

  # T3 권장 절차(같은 서버를 이번에는 올바른 경로로 종료)
  $safe = Stop-AtlasServerSafely -Port $port -ExpectedDir $ReleaseDir -DbFile (Join-Path $d 'consult-records.sqlite') -CliPath $Cli
  $r = Get-TrialResult 'T3_stop_atlas_server_safely' $d $saved $port
  $r | Add-Member safe_stop $safe.reason; $r | Add-Member offline_backup_records $(if ($safe.backup) { $safe.backup.records } else { $null }); $results += $r
} finally {
  # 이 스크립트가 띄운 시험 서버만 정리(다른 프로세스는 건드리지 않음)
  foreach ($sp in $script:Started) { if (-not $sp.HasExited) { Stop-Process -Id $sp.Id -Force -ErrorAction SilentlyContinue; [void]$sp.WaitForExit(10000) } }
  if (-not $Keep) { foreach ($x in $dirs) { Remove-Item -Recurse -Force $x -ErrorAction SilentlyContinue } }
}

$summary = [ordered]@{ checked_at = (Get-Date).ToString('s'); release = $ReleaseDir; node = (& $Node -p 'process.versions.node'); results = $results }
$summary | ConvertTo-Json -Depth 6
$t3 = $results | Where-Object name -eq 'T3_stop_atlas_server_safely'
$t4 = $results | Where-Object name -eq 'T4_protect_other_process'
$pass = $t3 -and $t3.safe_stop -eq 'OK' -and $t3.integrity -eq 'ok' -and $t3.records -eq $t3.saved -and $t3.offline_backup_records -eq $t3.saved -and $t4.refused -and $t4.target_still_alive
Write-Host ("SAFE_STOP_VERDICT: " + $(if ($pass) { 'PASS' } else { 'FAIL' }))
if (-not $pass) { exit 1 }
