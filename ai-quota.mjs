#!/usr/bin/env node
// Сборщик лимитов Claude и Codex для Touch Bar. Node 18+, без зависимостей.
// Пишет кэш; виджет (--widget) читает только кэш и в сеть не ходит.
//
//   node ai-quota.mjs --once                 один опрос, запись кэша
//   node ai-quota.mjs --daemon --interval 300
//   node ai-quota.mjs --widget claude|codex  JSON для Shell Script виджета BTT
//   node ai-quota.mjs --json                 показать кэш
//
// Источники: --claude-source statusline|codexbar  --codex-source app-server|codexbar
// Правила: связку ключей (Keychain) и токены не трогаем вообще. Claude берём из строки состояния Claude Code
// (scripts/claude-statusline.mjs пишет только проценты и время сброса).
// Эндпоинт Claude опрашивается не чаще раза в 5 минут, после 429 пауза удваивается до часа.

import { execFile, spawn } from 'node:child_process';
import { promises as fs, existsSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  normalizeClaude, claudeStatuslineToUsage, normalizeCodex, normalizeCodexBar, renderTile,
} from './lib/quota-core.mjs';
import { summarizeClaude, summarizeCodex, parseTail } from './lib/progress.mjs';
import { SOURCES, parseSource, marketNeeds, parseSpot, parseFxRate, parseWeather, mergeField } from './lib/monitor-core.mjs';

const CACHE_DIR = path.join(os.homedir(), 'Library/Caches/touchbar-layers');
const CACHE_FILE = path.join(CACHE_DIR, 'quota.json');
const MONITOR_FILE = path.join(CACHE_DIR, 'monitor.json');
const ACTIVITY_FILE = path.join(CACHE_DIR, 'activity.json');
const CLAUDE_STATUSLINE_FILE = path.join(CACHE_DIR, 'claude-statusline.json');
const SETTINGS_FILE = new URL('./config/settings.json', import.meta.url);
const PROFILES_FILE = new URL('./config/profiles.json', import.meta.url);
const CODEX_FALLBACKS = [
  '/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex',
  '/Applications/Codex.app/Contents/Resources/codex',
  '/opt/homebrew/bin/codex',
  '/usr/local/bin/codex',
];

function parseArgs(argv) {
  const a = { interval: 300, claudeSource: 'statusline', codexSource: 'app-server' };
  for (let i = 0; i < argv.length; i++) {
    const k = argv[i];
    const next = () => argv[++i];
    if (k === '--once') a.once = true;
    else if (k === '--daemon') a.daemon = true;
    else if (k === '--interval') a.interval = Math.max(300, Number(next()) || 300);
    else if (k === '--widget') a.widget = next();
    else if (k === '--json') a.json = true;
    else if (k === '--claude-source') a.claudeSource = next();
    else if (k === '--codex-source') a.codexSource = next();
    else if (k === '--codex-bin') a.codexBin = next();
    else if (k === '--only') a.only = next();
    else if (k === '--help' || k === '-h') a.help = true;
  }
  a.codexBin ??= process.env.TBL_CODEX_BIN;
  return a;
}

// ---------- кэш ----------
async function readCache() {
  try { return JSON.parse(await fs.readFile(CACHE_FILE, 'utf8')); } catch { return { version: 1, providers: {} }; }
}
async function writeCache(c) {
  await fs.mkdir(CACHE_DIR, { recursive: true });
  const tmp = `${CACHE_FILE}.${process.pid}.tmp`;
  await fs.writeFile(tmp, JSON.stringify(c, null, 2), { mode: 0o600 });
  await fs.rename(tmp, CACHE_FILE);
}

// Успех заменяет окна; ошибка оставляет прошлые окна и прошлый fetchedAt, ставит error.
function merge(prev, result, now) {
  const base = prev ?? {};
  if (result.ok) {
    return { ...base, windows: result.windows, plan: result.plan ?? base.plan ?? null, fetchedAt: result.fetchedAt ?? new Date(now).toISOString(), error: null, source: result.source };
  }
  return { ...base, windows: base.windows ?? [], error: result.error, errorAt: new Date(now).toISOString(), source: result.source };
}

// ---------- helpers ----------
function run(cmd, args, { timeout = 15000 } = {}) {
  return new Promise((resolve) => {
    execFile(cmd, args, { timeout, maxBuffer: 4 << 20, encoding: 'utf8' }, (err, stdout, stderr) => {
      resolve({ code: err ? (err.code ?? 1) : 0, killed: !!err?.killed, stdout, stderr });
    });
  });
}

async function which(name) {
  for (const dir of (process.env.PATH || '').split(':')) {
    const p = path.join(dir, name);
    if (dir && existsSync(p)) return p;
  }
  return null;
}

// ---------- Claude: строка состояния Claude Code (основной источник) ----------
// Файл пишет scripts/claude-statusline.mjs, когда Claude Code обновляет строку состояния.
async function fetchClaudeStatusline() {
  let d;
  try { d = JSON.parse(await fs.readFile(CLAUDE_STATUSLINE_FILE, 'utf8')); } catch { return { ok: false, error: 'no_statusline_yet', source: 'statusline' }; }
  const { windows } = normalizeClaude(claudeStatuslineToUsage(d.rate_limits));
  if (!windows.length) return { ok: false, error: 'no_windows', source: 'statusline' };
  return { ok: true, windows, source: 'statusline', fetchedAt: d.capturedAt };
}
async function statuslineMtime() {
  try { return (await fs.stat(CLAUDE_STATUSLINE_FILE)).mtimeMs; } catch { return 0; }
}

// ---------- Codex: app-server JSON-RPC по stdio ----------
async function codexBin(args) {
  if (args.codexBin) return args.codexBin;
  return (await which('codex')) ?? CODEX_FALLBACKS.find((p) => existsSync(p)) ?? null;
}

async function fetchCodexAppServer(args) {
  const bin = await codexBin(args);
  if (!bin) return { ok: false, error: 'codex_not_found', source: 'app-server' };
  return new Promise((resolve) => {
    const p = spawn(bin, ['app-server'], { stdio: ['pipe', 'pipe', 'ignore'] });
    let buf = '';
    let done = false;
    const finish = (r) => { if (done) return; done = true; clearTimeout(t); try { p.kill(); } catch {} resolve(r); };
    const t = setTimeout(() => finish({ ok: false, error: 'timeout', source: 'app-server' }), 20000);
    const send = (o) => { try { p.stdin.write(JSON.stringify(o) + '\n'); } catch {} };
    p.on('error', () => finish({ ok: false, error: 'spawn_failed', source: 'app-server' }));
    p.on('exit', () => finish({ ok: false, error: 'exited', source: 'app-server' }));
    p.stdout.on('data', (d) => {
      buf += d;
      let i;
      while ((i = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, i); buf = buf.slice(i + 1);
        if (!line.trim()) continue;
        let m; try { m = JSON.parse(line); } catch { continue; }
        if (m.id === 1) {
          if (m.error) return finish({ ok: false, error: 'init_failed', source: 'app-server' });
          send({ method: 'initialized' });
          send({ method: 'account/rateLimits/read', id: 2 });
        } else if (m.id === 2) {
          if (m.error) return finish({ ok: false, error: 'rpc_error', source: 'app-server' });
          const { windows, plan } = normalizeCodex(m.result);
          finish(windows.length ? { ok: true, windows, plan, source: 'app-server' } : { ok: false, error: 'no_windows', source: 'app-server' });
        }
      }
    });
    send({ method: 'initialize', id: 1, params: { clientInfo: { name: 'touchbar-layers', title: 'TouchBar Layers', version: '0.1.0' } } });
  });
}

// ---------- CodexBar ----------
async function fetchCodexBar(provider) {
  const bin = (await which('codexbar')) ?? ['/opt/homebrew/bin/codexbar', '/usr/local/bin/codexbar'].find((p) => existsSync(p));
  if (!bin) return { ok: false, error: 'codexbar_not_found', source: 'codexbar' };
  const r = await run(bin, ['usage', '--provider', provider, '--format', 'json', '--json-only'], { timeout: 30000 });
  const codes = { 2: 'provider_missing', 3: 'parse_error', 4: 'timeout' };
  if (r.code !== 0) return { ok: false, error: codes[r.code] ?? `exit_${r.code}`, source: 'codexbar' };
  let j; try { j = JSON.parse(r.stdout); } catch { return { ok: false, error: 'bad_json', source: 'codexbar' }; }
  const entry = Array.isArray(j) ? j.find((e) => e.provider === provider) ?? j[0] : j;
  const { windows } = normalizeCodexBar(entry);
  return windows.length ? { ok: true, windows, source: 'codexbar' } : { ok: false, error: 'no_windows', source: 'codexbar' };
}

// ---------- Monitor: курсы и погода ----------
async function getJson(url) {
  try {
    const r = await fetch(url, { headers: { 'User-Agent': 'touchbar-layers/0.1' }, signal: AbortSignal.timeout(15000) });
    return r.ok ? await r.json() : null;
  } catch { return null; }
}

async function collectMonitor() {
  const now = Date.now();
  let prev = {};
  try { prev = JSON.parse(await fs.readFile(MONITOR_FILE, 'utf8')); } catch {}
  let settings = {};
  // Рабочая копия настроек — в Application Support (её читает и приложение); иначе из репозитория.
  for (const f of [path.join(os.homedir(), 'Library/Application Support/touchbar-layers/settings.json'), SETTINGS_FILE]) {
    try { settings = JSON.parse(await fs.readFile(f, 'utf8')); break; } catch {}
  }
  // Место для погоды: автоопределение (location.json от приложения, если включено и свежее) или город из настроек.
  let w = settings.weather ?? {};
  if (settings.location?.auto) {
    try {
      const loc = JSON.parse(await fs.readFile(path.join(os.homedir(), 'Library/Application Support/touchbar-layers/location.json'), 'utf8'));
      if (Number.isFinite(loc.lat) && Number.isFinite(loc.lon) && Date.now() - Date.parse(loc.at) < 7 * 86400_000) {
        w = { name: null, lat: Math.round(loc.lat * 10) / 10, lon: Math.round(loc.lon * 10) / 10 };
      }
    } catch {}
  }
  // Курсы: только те, что стоят плитками в раскладке пользователя (profiles.json).
  let profiles = [];
  for (const f of [path.join(os.homedir(), 'Library/Application Support/touchbar-layers/profiles.json'), PROFILES_FILE]) {
    try { profiles = JSON.parse(await fs.readFile(f, 'utf8')).profiles ?? []; break; } catch {}
  }
  const need = marketNeeds(profiles);
  const [cryptoJ, fxJ, wJ] = await Promise.all([
    Promise.all(need.crypto.map((s) => getJson(SOURCES.crypto(s)))),
    Promise.all(need.fxBases.map((b) => getJson(SOURCES.fxBase(b)))),
    Number.isFinite(w.lat) && Number.isFinite(w.lon) ? getJson(SOURCES.weather(w.lat, w.lon)) : null,
  ]);
  const wx = parseWeather(wJ);
  const out = { version: 2 };
  for (const src of need.sources) {
    const q = parseSource(src);
    const v = q.kind === 'crypto'
      ? parseSpot(cryptoJ[need.crypto.indexOf(q.sym)], q.sym)
      : parseFxRate(fxJ[need.fxBases.indexOf(q.base)], q.base, q.quote);
    out[src] = mergeField(prev[src], v, now);
  }
  Object.assign(out, {
    tempC: mergeField(prev.tempC, wx?.tempC ?? null, now),
    weatherCode: mergeField(prev.weatherCode, wx?.code ?? null, now),
    isDay: mergeField(prev.isDay, wx?.isDay ?? null, now),
    weatherPlace: w.name ?? null,
    updatedAt: new Date(now).toISOString(),
  });
  await fs.mkdir(CACHE_DIR, { recursive: true });
  const tmp = `${MONITOR_FILE}.${process.pid}.tmp`;
  await fs.writeFile(tmp, JSON.stringify(out, null, 2), { mode: 0o600 });
  await fs.rename(tmp, MONITOR_FILE);
  return out;
}

// ---------- Active sessions ----------
// A session counts as working when its transcript was written in the last ACTIVE_MS.
// Claude Code: ~/.claude/projects/<project>/<session>.jsonl (subagent transcripts live deeper and are skipped).
// Codex: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl (only today's and yesterday's folders are scanned).
// Only file times are read, never the contents.
// Files touched in this window are candidates; whether a session is live is then read from the
// transcript itself (mid-task, or waiting on the person), so long steps stay live and finished ones drop at once.
const ACTIVE_MS = 30 * 60_000;
const QUIET_MS = 120_000;
async function recentFiles(dir, now) {
  let names = [];
  try { names = await fs.readdir(dir); } catch { return []; }
  const out = [];
  await Promise.all(names.filter((f) => f.endsWith('.jsonl')).map(async (f) => {
    const p = path.join(dir, f);
    try { if (now - (await fs.stat(p)).mtimeMs < ACTIVE_MS) out.push(p); } catch {}
  }));
  return out;
}
// Claude Code writes the session title as {"type":"custom-title","customTitle":"…"} on every turn,
// so the last 256 KB of the transcript always holds the current one.
const titleCache = new Map();
async function claudeTitle(file) {
  const mt = (await fs.stat(file).catch(() => null))?.mtimeMs;
  const hit = titleCache.get(file);
  if (hit && hit.mtime === mt) return hit.value;
  const value = await claudeTitleRead(file);
  titleCache.set(file, { mtime: mt, value });
  return value;
}
async function claudeTitleRead(file) {
  let fh;
  try {
    fh = await fs.open(file, 'r');
    const { size } = await fh.stat();
    const len = Math.min(size, 256 * 1024);
    const buf = Buffer.alloc(len);
    await fh.read(buf, 0, len, size - len);
    const ms = [...buf.toString('utf8').matchAll(/"customTitle":"((?:[^"\\]|\\.)*)"/g)];
    if (ms.length) return JSON.parse(`"${ms[ms.length - 1][1]}"`);
  } catch {} finally { await fh?.close(); }
  return 'Untitled session';
}
// Codex keeps thread titles in its local database (read-only access).
async function codexTitle(file) {
  if (titleCache.has(file) && titleCache.get(file).value !== 'Untitled session') return titleCache.get(file).value;
  const value = await codexTitleRead(file);
  titleCache.set(file, { value });
  return value;
}
async function codexTitleRead(file) {
  const db = path.join(os.homedir(), '.codex/state_5.sqlite');
  const q = `select coalesce(nullif(name,''), nullif(title,''), nullif(preview,''), 'Untitled session') from threads where rollout_path='${file.replaceAll("'", "''")}' limit 1;`;
  const r = await run('/usr/bin/sqlite3', ['-readonly', `file:${db}?mode=ro`, q], { timeout: 5000 });
  return (r.code === 0 && r.stdout.trim().split('\n')[0]) || 'Untitled session';
}
// Progress summary of a live session, re-parsed only when its transcript changed.
const progressCache = new Map();
async function progress(file, kind) {
  try {
    const st = await fs.stat(file);
    const hit = progressCache.get(file);
    if (hit && hit.mtime === st.mtimeMs) return hit.value;
    const len = Math.min(st.size, 2 * 1024 * 1024);
    const fh = await fs.open(file, 'r');
    const buf = Buffer.alloc(len);
    try { await fh.read(buf, 0, len, st.size - len); } finally { await fh.close(); }
    const lines = parseTail(buf.toString('utf8'), len < st.size);
    const value = kind === 'codex' ? summarizeCodex(lines) : summarizeClaude(lines);
    progressCache.set(file, { mtime: st.mtimeMs, value });
    return value;
  } catch { return null; }
}
async function countActive() {
  const now = Date.now();
  const home = os.homedir();
  const claudeRoot = path.join(home, '.claude/projects');
  let projects = [];
  try { projects = await fs.readdir(claudeRoot); } catch {}
  // Skip this tool's own background Claude check (it runs in the touchbar-layers/probe folder).
  projects = projects.filter((d) => !d.endsWith('touchbar-layers-probe'));
  const claudeFiles = (await Promise.all(projects.map((d) => recentFiles(path.join(claudeRoot, d), now)))).flat();
  const day = (t) => { const d = new Date(t); return path.join(home, '.codex/sessions', String(d.getFullYear()), String(d.getMonth() + 1).padStart(2, '0'), String(d.getDate()).padStart(2, '0')); };
  const codexDirs = [...new Set([day(now), day(now - 86_400_000)])];
  const codexFiles = (await Promise.all(codexDirs.map((d) => recentFiles(d, now)))).flat();
  const describe = (kind, titleOf) => async (f) => {
    const pr = await progress(f, kind);
    if (!pr || pr.state === 'done') return null;
    // Mid-task but silent for a while with nothing running: most likely closed or crashed, not live.
    const quiet = now - (Date.parse(pr.lastAt ?? '') || 0);
    if (pr.state === 'working' && !pr.openTool && quiet > QUIET_MS) return null;
    return { id: path.basename(f, '.jsonl'), name: await titleOf(f), ...pr };
  };
  const live = async (files, kind, titleOf) => (await Promise.all(files.map(describe(kind, titleOf)))).filter(Boolean);
  const sessions = {
    claude: await live(claudeFiles, 'claude', claudeTitle),
    codex: await live(codexFiles, 'codex', codexTitle),
  };
  for (const k of Object.keys(sessions)) sessions[k].sort((a, b) => a.name.localeCompare(b.name));
  for (const c of [progressCache, titleCache]) for (const f of c.keys()) if (!claudeFiles.includes(f) && !codexFiles.includes(f)) c.delete(f);
  const names = { claude: sessions.claude.map((x) => x.name), codex: sessions.codex.map((x) => x.name) };
  return { claude: sessions.claude.length, codex: sessions.codex.length, names, sessions };
}
let lastActivity = '';
async function writeActivity() {
  try {
    const a = await countActive();
    const key = JSON.stringify(a);
    if (key === lastActivity) return;
    lastActivity = key;
    await fs.mkdir(CACHE_DIR, { recursive: true });
    const tmp = `${ACTIVITY_FILE}.${process.pid}.tmp`;
    await fs.writeFile(tmp, JSON.stringify({ ...a, updatedAt: new Date().toISOString() }), { mode: 0o600 });
    await fs.rename(tmp, ACTIVITY_FILE);
  } catch (e) { console.error('activity failed:', e?.message); }
}

// ---------- цикл ----------
async function collect(args) {
  const now = Date.now();
  const cache = await readCache();
  cache.providers ??= {};
  const want = (p) => !args.only || args.only === p;

  const tasks = [];
  if (want('claude')) {
    tasks.push((async () => {
      if (args.claudeSource === 'statusline') {
        cache.providers.claude = merge(cache.providers.claude, await fetchClaudeStatusline(), now);
      } else if (args.claudeSource === 'codexbar') {
        cache.providers.claude = merge(cache.providers.claude, await fetchCodexBar('claude'), now);
      }
    })());
  }
  if (want('codex')) {
    tasks.push((async () => {
      const r = args.codexSource === 'codexbar' ? await fetchCodexBar('codex') : await fetchCodexAppServer(args);
      cache.providers.codex = merge(cache.providers.codex, r, now);
    })());
  }
  if (want('monitor')) tasks.push(collectMonitor().catch((e) => console.error('monitor failed:', e?.message)));
  await Promise.all(tasks);
  cache.version = 1;
  cache.updatedAt = new Date(now).toISOString();
  await writeCache(cache);
  return cache;
}

function summary(cache) {
  const out = {};
  for (const [k, p] of Object.entries(cache.providers ?? {})) {
    out[k] = { error: p.error ?? null, fetchedAt: p.fetchedAt ?? null, windows: (p.windows ?? []).map((w) => `${w.label}: ${w.remainingPercent}% left, resets ${w.resetsAt ?? '?'}`) };
  }
  return out;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.help) {
    console.log('usage: ai-quota.mjs --once | --daemon [--interval 300] | --widget claude|codex | --json');
    return;
  }
  if (args.widget) {
    const cache = await readCache();
    const name = args.widget === 'codex' ? 'Codex' : 'Claude';
    const staleAfterMs = 30 * 60_000;
    const tile = renderTile(name, cache.providers?.[args.widget], { staleAfterMs });
    delete tile.color;
    process.stdout.write(JSON.stringify(tile));
    return;
  }
  if (args.json) { console.log(JSON.stringify(await readCache(), null, 2)); return; }
  if (args.daemon) {
    // Полный опрос раз в interval; файл строки состояния Claude проверяем каждые 15 с (он локальный, сеть не нужна).
    let seen = await statuslineMtime();
    let tick = 0;
    for (;;) {
      await writeActivity();
      try { await collect(args); } catch (e) { console.error(new Date().toISOString(), 'collect failed:', e?.message); }
      const until = Date.now() + args.interval * 1000;
      while (Date.now() < until) {
        await new Promise((r) => setTimeout(r, 3_000));
        await writeActivity();
        if ((tick = (tick + 1) % 5) !== 0) continue;
        const m = await statuslineMtime();
        if (args.claudeSource === 'statusline' && m !== seen) {
          seen = m;
          try { await collect({ ...args, only: 'claude' }); } catch (e) { console.error('claude refresh failed:', e?.message); }
        }
      }
    }
  }
  const cache = await collect(args);
  console.log(JSON.stringify(summary(cache), null, 2));
}

main().catch((e) => { console.error('fatal:', e?.message); process.exit(1); });
