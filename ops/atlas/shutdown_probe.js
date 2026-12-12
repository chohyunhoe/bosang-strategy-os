#!/usr/bin/env node
'use strict';
// ATLAS 운영 전환 전 검증: 서버 종료 방식별 상담 DB 영향 실측 (운영 포트·운영 DB를 쓰지 않는다)
// 사용: node ops/atlas/shutdown_probe.js --src <릴리스 또는 소스 루트> [--port 47310]
//   <src>/scripts/field_server.js, <src>/scripts/consult_db.js 를 "읽기 전용"으로 실행한다.
//   매 시험마다 OS 임시폴더에 새 StateDir·시험 DB·빈 .env·더미 페이지를 만들고 끝나면 지운다.
// 결과(JSON): 종료 방식별 stop 백업 생성, lock 잔존, DB 무결성, 기록 건수, 같은 DB 재기동, 강제종료 후 CLI 백업 보완.
// 주의: Windows에서 child.kill('SIGTERM'|'SIGINT')는 Node 문서상 무조건 종료(TerminateProcess)이므로
//       Windows 결과는 'graceful' 행도 강제 종료와 같게 나와야 정상이다. 이 차이 자체가 검증 대상이다.
const { spawn, spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');

const argv = process.argv.slice(2);
const arg = (n, f = null) => { const i = argv.indexOf(`--${n}`); return i >= 0 ? argv[i + 1] : f; };
const SRC = path.resolve(arg('src', '.'));
const BASE_PORT = Number(arg('port', 47310));
const FORBIDDEN_PORTS = new Set([4190, 4200, 4210]); // 운영 포트 보호
const SERVER = path.join(SRC, 'scripts', 'field_server.js');
const CLI = path.join(SRC, 'scripts', 'consult_db.js');
if (!fs.existsSync(SERVER) || !fs.existsSync(CLI)) { console.error(`field_server.js/consult_db.js 없음: ${SRC}`); process.exit(2); }
let sqlite; try { sqlite = require('node:sqlite'); } catch (_e) { console.error('Node 22.13+ 필요(node:sqlite)'); process.exit(2); }

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function up(port) { for (let i = 0; i < 80; i++) { try { const r = await fetch(`http://127.0.0.1:${port}/__field/records`); if (r.status) return true; } catch (_e) { /* not yet */ } await sleep(100); } return false; }
function dbFacts(file) {
  const d = new sqlite.DatabaseSync(file, { readOnly: true });
  try { return { integrity: Object.values(d.prepare('PRAGMA integrity_check').get())[0], records: d.prepare('SELECT count(*) n FROM consult_records').get().n }; } finally { d.close(); }
}
function startServer(dir, port) {
  return spawn(process.execPath, [SERVER, '--page', path.join(dir, 'p.html'), '--port', String(port), '--env', path.join(dir, '.env'), '--db', path.join(dir, 'consult-records.sqlite')],
    { cwd: SRC, env: { ...process.env, BSO_FIELD_STATE_DIR: dir }, stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true });
}

async function trial(name, port, stopFn) {
  if (FORBIDDEN_PORTS.has(port) || FORBIDDEN_PORTS.has(port + 1)) throw new Error('운영 포트 사용 금지');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), `atlas-stop-${name}-`));
  const db = path.join(dir, 'consult-records.sqlite');
  fs.writeFileSync(path.join(dir, 'p.html'), '<!doctype html><title>probe</title>'); fs.writeFileSync(path.join(dir, '.env'), '');
  const r = { name, port };
  try {
    const child = startServer(dir, port);
    let log = ''; child.stdout.on('data', (d) => { log += d; }); child.stderr.on('data', (d) => { log += d; });
    const exited = new Promise((res) => child.on('exit', (code, sig) => res({ code, sig })));
    if (!(await up(port))) { child.kill(); r.error = 'SERVER_NOT_UP'; r.log_tail = log.slice(-400); return r; }
    let saved = 0;
    for (let n = 1; n <= 3; n++) {
      const id = `C-20261212-10000${n}-probe${n}`;
      const res = await fetch(`http://127.0.0.1:${port}/__field/records/${id}`, { method: 'PUT', headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ base_rev: 0, record: { consulted_at: '2026-12-12T10:00:00+09:00', project: 'PROBE', common_memo: `probe ${n}`, parcels: [{ jibun: `${n}` }] } }) });
      if ((await res.json()).ok) saved++;
    }
    r.saved = saved;
    stopFn(child);
    const ex = await Promise.race([exited, sleep(8000).then(() => null)]);
    if (!ex) { child.kill('SIGKILL'); r.exit = 'TIMEOUT_FORCED'; } else r.exit = ex;
    const backups = () => (fs.existsSync(path.join(dir, 'backups')) ? fs.readdirSync(path.join(dir, 'backups')) : []);
    r.stop_backup = backups().some((f) => /-stop\.sqlite$/.test(f));
    r.stop_log_line = /stop backup/.test(log);
    r.lock_left = fs.existsSync(`${db}.lock`);
    Object.assign(r, dbFacts(db));
    if (!r.stop_backup) { // 강제 종료 보완: 서버가 멈춘 뒤 오프라인 CLI 백업
      const cli = spawnSync(process.execPath, [CLI, 'backup', '--db', db], { cwd: SRC, env: { ...process.env, BSO_FIELD_STATE_DIR: dir }, encoding: 'utf8', windowsHide: true });
      const f = backups().find((x) => /-cli\.sqlite$/.test(x));
      r.cli_backup = { exit: cli.status, file: Boolean(f), ...(f ? dbFacts(path.join(dir, 'backups', f)) : {}) };
    }
    const c2 = startServer(dir, port + 1); // 같은 DB로 재기동(원복 시 이전 버전 재기동 조건)
    r.restart_same_db = await up(port + 1);
    c2.kill(); await new Promise((res) => c2.on('exit', res));
    return r;
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
}

(async () => {
  const out = { platform: process.platform, node: process.versions.node, src: SRC, trials: [] };
  out.trials.push(await trial('sigterm', BASE_PORT, (c) => c.kill('SIGTERM')));
  out.trials.push(await trial('sigint', BASE_PORT + 10, (c) => c.kill('SIGINT')));
  out.trials.push(await trial('force', BASE_PORT + 20, (c) => c.kill('SIGKILL')));
  console.log(JSON.stringify(out, null, 2));
  const bad = out.trials.filter((t) => t.error || t.integrity !== 'ok' || t.records !== t.saved || !t.restart_same_db || (!t.stop_backup && !(t.cli_backup && t.cli_backup.records === t.saved)));
  process.exit(bad.length ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
