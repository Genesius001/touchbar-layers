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
import { summarizeClaude, summarizeCodex, parseTail, sessionProviders } from './lib/progress.mjs';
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

// ---------- Live sessions (opt-in "sessions" tile) ----------
// Runs only for providers that have a "sessions" tile in profiles.json; without one nothing is read.
// A session is live when its transcript shows it mid-task (or waiting on the person), read by lib/progress.mjs.
// Only short plain-words summaries are written to the cache, never commands, code or file contents.
const RECENT_MS = 30 * 60_000;  // candidates: transcripts changed in the last 30 minutes
const QUIET_MS = 120_000;       // mid-task, nothing running and silent this long: closed or crashed

async function layoutProfiles() {
  for (const f of [path.join(os.homedir(), 'Library/Application Support/touchbar-layers/profiles.json'), PROFILES_FILE]) {
    try { return JSON.parse(await fs.readFile(f, 'utf8')).profiles ?? []; } catch {}
  }
  return [];
}

// Claude Code: ~/.claude/projects/<project>/<session>.jsonl (subagent transcripts live deeper and are skipped).
async function claudeCandidates(now) {
  const root = path.join(os.homedir(), '.claude/projects');
  let dirs = [];
  try { dirs = await fs.readdir(root); } catch { return []; }
  // Skip this tool's own background Claude check (it runs in the touchbar-layers/probe folder).
  dirs = dirs.filter((d) => !d.endsWith('touchbar-layers-probe'));
  const out = [];
  await Promise.all(dirs.map(async (d) => {
    let names = [];
    try { names = await fs.readdir(path.join(root, d)); } catch { return; }
    await Promise.all(names.filter((f) => f.endsWith('.jsonl')).map(async (f) => {
      const file = path.join(root, d, f);
      try { if (now - (await fs.stat(file)).mtimeMs < RECENT_MS) out.push({ file }); } catch {}
    }));
  }));
  return out;
}

// Codex: threads updated recently, from its own threads table (read-only). Old threads that are continued
// keep writing to the rollout file in the folder of the day they started, so day folders are not scanned.
async function codexCandidates(now) {
  const db = path.join(os.homedir(), '.codex/state_5.sqlite');
  if (!existsSync(db)) return [];
  const q = `select rollout_path, coalesce(nullif(name,''), nullif(title,''), nullif(preview,''), 'Untitled session') from threads where archived = 0 and updated_at_ms > ${now - RECENT_MS};`;
  const r = await run('/usr/bin/sqlite3', ['-readonly', '-separator', '\t', `file:${db}?mode=ro`, q], { timeout: 5000 });
  if (r.code !== 0) return [];
  return r.stdout.split('\n').filter(Boolean).map((l) => {
    const [file, ...t] = l.split('\t');
    return { file, title: t.join('\t').split('\n')[0] };
  }).filter((c) => c.file && existsSync(c.file));
}

// Claude Code writes the session title as {"type":"custom-title","customTitle":"…"} on every turn.
function claudeTitle(text) {
  const ms = [...text.matchAll(/"customTitle":"((?:[^"\\]|\\.)*)"/g)];
  try { return ms.length ? JSON.parse(`"${ms[ms.length - 1][1]}"`) : 'Untitled session'; } catch { return 'Untitled session'; }
}

// Summary of one transcript, re-read only when the file changed.
const summaryCache = new Map();
async function summarize(c, kind) {
  try {
    const st = await fs.stat(c.file);
    const hit = summaryCache.get(c.file);
    if (hit && hit.mtime === st.mtimeMs) return hit.value;
    const len = Math.min(st.size, 2 * 1024 * 1024);
    const fh = await fs.open(c.file, 'r');
    const buf = Buffer.alloc(len);
    try { await fh.read(buf, 0, len, st.size - len); } finally { await fh.close(); }
    const text = buf.toString('utf8');
    const lines = parseTail(text, len < st.size);
    const value = {
      id: path.basename(c.file, '.jsonl'),
      name: kind === 'codex' ? c.title : claudeTitle(text),
      ...(kind === 'codex' ? summarizeCodex(lines) : summarizeClaude(lines)),
    };
    summaryCache.set(c.file, { mtime: st.mtimeMs, value });
    return value;
  } catch { return null; }
}

async function liveSessions(kind, now) {
  const cands = kind === 'codex' ? await codexCandidates(now) : await claudeCandidates(now);
  const all = await Promise.all(cands.map((c) => summarize(c, kind)));
  return all.filter((s) => {
    if (!s || s.state === 'done') return false;
    const quiet = now - (Date.parse(s.lastAt ?? '') || 0);
    return !(s.state === 'working' && !s.openTool && quiet > QUIET_MS);
  }).sort((a, b) => a.name.localeCompare(b.name));
}

let lastActivity = '';
async function writeActivity(providers) {
  try {
    if (!providers.size) {
      // Tile removed: drop the cache so nothing about sessions stays on disk.
      if (lastActivity !== 'off') { await fs.rm(ACTIVITY_FILE, { force: true }); summaryCache.clear(); lastActivity = 'off'; }
      return;
    }
    const now = Date.now();
    const out = { claude: 0, codex: 0, sessions: {} };
    for (const k of providers) {
      out.sessions[k] = await liveSessions(k, now);
      out[k] = out.sessions[k].length;
    }
    const key = JSON.stringify(out);
    if (key === lastActivity) return;
    lastActivity = key;
    await fs.mkdir(CACHE_DIR, { recursive: true });
    const tmp = `${ACTIVITY_FILE}.${process.pid}.tmp`;
    await fs.writeFile(tmp, JSON.stringify({ ...out, updatedAt: new Date().toISOString() }), { mode: 0o600 });
    await fs.rename(tmp, ACTIVITY_FILE);
  } catch (e) { console.error('sessions failed:', e?.message); }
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
    // Live sessions refresh every 3 s, but only while a "sessions" tile exists (checked every 15 s).
    let providers = sessionProviders(await layoutProfiles());
    let tick = 0;
    for (;;) {
      try { await collect(args); } catch (e) { console.error(new Date().toISOString(), 'collect failed:', e?.message); }
      const until = Date.now() + args.interval * 1000;
      while (Date.now() < until) {
        await new Promise((r) => setTimeout(r, providers.size ? 3_000 : 15_000));
        await writeActivity(providers);
        if (providers.size && (tick = (tick + 1) % 5) !== 0) continue;
        const before = providers.size;
        providers = sessionProviders(await layoutProfiles());
        if (before && !providers.size) await writeActivity(providers);  // tile removed: clean up right away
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
