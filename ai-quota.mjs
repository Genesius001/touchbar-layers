#!/usr/bin/env node
// Claude and Codex limits collector for the Touch Bar. Node 18+, no dependencies.
// Writes a cache; the widget (--widget) only reads the cache and never uses the network.
//
//   node ai-quota.mjs --once                 poll once and write the cache
//   node ai-quota.mjs --daemon --interval 300
//   node ai-quota.mjs --widget claude|codex  JSON for a BTT Shell Script widget
//   node ai-quota.mjs --json                 show the cache
//
// Sources: --claude-source statusline|codexbar  --codex-source app-server|codexbar
// Rules: never touch the Keychain or tokens. Claude data comes from `claude -p /usage` (it uses none of the limit),
// and between polls from the Claude Code status line (scripts/claude-statusline.mjs writes only percentages and reset times).

import { execFile, spawn } from 'node:child_process';
import { promises as fs, existsSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  normalizeClaude, claudeStatuslineToUsage, claudeUsageText, claudeSignedOut, normalizeCodex, normalizeCodexBar, renderTile,
} from './lib/quota-core.mjs';
import { SOURCES, parseSource, marketNeeds, parseSpot, parseFxRate, parseWeather, mergeField } from './lib/monitor-core.mjs';

const CACHE_DIR = path.join(os.homedir(), 'Library/Caches/touchbar-layers');
const CACHE_FILE = path.join(CACHE_DIR, 'quota.json');
const MONITOR_FILE = path.join(CACHE_DIR, 'monitor.json');
const CLAUDE_STATUSLINE_FILE = path.join(CACHE_DIR, 'claude-statusline.json');
const CLAUDE_BIN = path.join(os.homedir(), '.local/bin/claude');
const PROBE_DIR = path.join(os.homedir(), 'Library/Application Support/touchbar-layers/probe');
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

// ---------- cache ----------
async function readCache() {
  try { return JSON.parse(await fs.readFile(CACHE_FILE, 'utf8')); } catch { return { version: 1, providers: {} }; }
}
async function writeCache(c) {
  await fs.mkdir(CACHE_DIR, { recursive: true });
  const tmp = `${CACHE_FILE}.${process.pid}.tmp`;
  await fs.writeFile(tmp, JSON.stringify(c, null, 2), { mode: 0o600 });
  await fs.rename(tmp, CACHE_FILE);
}

// Success replaces the windows; an error keeps the previous windows and fetchedAt and sets error.
function merge(prev, result, now) {
  const base = prev ?? {};
  if (result.ok) {
    return { ...base, windows: result.windows, plan: result.plan ?? base.plan ?? null, fetchedAt: result.fetchedAt ?? new Date(now).toISOString(), error: null, source: result.source };
  }
  return { ...base, windows: base.windows ?? [], error: result.error, errorAt: new Date(now).toISOString(), source: result.source };
}

// ---------- helpers ----------
function run(cmd, args, { timeout = 15000, cwd } = {}) {
  return new Promise((resolve) => {
    const p = execFile(cmd, args, { timeout, cwd, maxBuffer: 4 << 20, encoding: 'utf8' }, (err, stdout, stderr) => {
      resolve({ code: err ? (err.code ?? 1) : 0, killed: !!err?.killed, stdout, stderr });
    });
    p.stdin?.end(); // claude -p waits for piped input otherwise
  });
}

async function which(name) {
  for (const dir of (process.env.PATH || '').split(':')) {
    const p = path.join(dir, name);
    if (dir && existsSync(p)) return p;
  }
  return null;
}

// ---------- Claude: `claude -p /usage`, the whole account (web, apps and other devices too), no tokens used ----------
async function fetchClaudeUsage() {
  const source = 'claude-usage';
  const bin = existsSync(CLAUDE_BIN) ? CLAUDE_BIN : await which('claude');
  if (!bin) return { ok: false, error: 'claude_not_found', source };
  await fs.mkdir(PROBE_DIR, { recursive: true });
  // An empty folder and no settings: no hooks, plugins or project files are loaded.
  const r = await run(bin, ['-p', '/usage', '--setting-sources', '', '--no-session-persistence'], { timeout: 30_000, cwd: PROBE_DIR });
  const { windows } = normalizeClaude(claudeUsageText(r.stdout));
  // Both windows or nothing: if the text changes and cannot be read, the last known numbers stay on the Touch Bar.
  if (r.code === 0 && windows.length === 2) return { ok: true, windows, source };
  // No limits: find out whether the Claude Code sign-in has expired, so the tile can say so.
  let auth = null;
  const a = await run(bin, ['auth', 'status'], { timeout: 15_000, cwd: PROBE_DIR });
  try { auth = JSON.parse(a.stdout); } catch {}
  if (claudeSignedOut(`${r.stdout}\n${r.stderr ?? ''}`, auth)) return { ok: false, error: 'not_signed_in', source };
  return { ok: false, error: r.code !== 0 ? 'no_answer' : 'unreadable_usage', source };
}

// ---------- Claude: Claude Code status line (between polls, and if /usage is unavailable) ----------
// scripts/claude-statusline.mjs writes the file when Claude Code updates its status line.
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

// ---------- Codex: app-server JSON-RPC over stdio ----------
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

// ---------- Monitor: rates and weather ----------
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
  // The working copy of the settings is in Application Support (the app reads it too); otherwise use the one in the repository.
  for (const f of [path.join(os.homedir(), 'Library/Application Support/touchbar-layers/settings.json'), SETTINGS_FILE]) {
    try { settings = JSON.parse(await fs.readFile(f, 'utf8')); break; } catch {}
  }
  // Weather location: detected automatically (location.json from the app, if enabled and fresh) or the city from the settings.
  let w = settings.weather ?? {};
  if (settings.location?.auto) {
    try {
      const loc = JSON.parse(await fs.readFile(path.join(os.homedir(), 'Library/Application Support/touchbar-layers/location.json'), 'utf8'));
      if (Number.isFinite(loc.lat) && Number.isFinite(loc.lon) && Date.now() - Date.parse(loc.at) < 7 * 86400_000) {
        w = { name: null, lat: Math.round(loc.lat * 10) / 10, lon: Math.round(loc.lon * 10) / 10 };
      }
    } catch {}
  }
  // Rates: only those that have tiles in the user's layout (profiles.json).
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

// ---------- loop ----------
async function collect(args) {
  const now = Date.now();
  const cache = await readCache();
  cache.providers ??= {};
  const want = (p) => !args.only || args.only === p;

  const tasks = [];
  if (want('claude')) {
    tasks.push((async () => {
      if (args.claudeSource === 'statusline') {
        const prev = cache.providers.claude;
        let r = args.statuslineOnly ? null : await fetchClaudeUsage();
        if (!r?.ok) {
          const s = await fetchClaudeStatusline();
          // Use the status line only when it has newer numbers. A missing or unchanged status line must not
          // replace the cache, or hide why /usage failed (for example, an expired sign-in).
          if (s.ok && (!prev?.fetchedAt || Date.parse(s.fetchedAt) > Date.parse(prev.fetchedAt))) r = s;
          else if (!r && !prev) r = s;
        }
        if (r) cache.providers.claude = merge(prev, r, now);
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
    // Full poll once per interval; the Claude status line file is checked every 15 s (it is local, no network needed).
    let seen = await statuslineMtime();
    for (;;) {
      try { await collect(args); } catch (e) { console.error(new Date().toISOString(), 'collect failed:', e?.message); }
      const until = Date.now() + args.interval * 1000;
      while (Date.now() < until) {
        await new Promise((r) => setTimeout(r, 15_000));
        const m = await statuslineMtime();
        if (args.claudeSource === 'statusline' && m !== seen) {
          seen = m;
          // Only the local status line file here: `claude -p /usage` starts Claude Code, so it runs once per interval.
          try { await collect({ ...args, only: 'claude', statuslineOnly: true }); } catch (e) { console.error('claude refresh failed:', e?.message); }
        }
      }
    }
  }
  const cache = await collect(args);
  console.log(JSON.stringify(summary(cache), null, 2));
}

main().catch((e) => { console.error('fatal:', e?.message); process.exit(1); });
