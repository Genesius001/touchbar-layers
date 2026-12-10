#!/usr/bin/env node
// Строка состояния Claude Code. Claude Code передаёт сюда JSON на stdin.
// Берём только rate_limits (проценты и время сброса), пишем в кэш Touch Bar Layers.
// Ничего про аккаунт, токены и переписку не сохраняем. Без зависимостей.
import { promises as fs } from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const DIR = path.join(os.homedir(), 'Library/Caches/touchbar-layers');
const FILE = path.join(DIR, 'claude-statusline.json');

let raw = '';
for await (const chunk of process.stdin) raw += chunk;
let input = {};
try { input = JSON.parse(raw); } catch {}

const rl = input?.rate_limits;
const pick = (w) => (w && typeof w.used_percentage === 'number'
  ? { used_percentage: w.used_percentage, resets_at: typeof w.resets_at === 'number' ? w.resets_at : null }
  : undefined);
const limits = rl && typeof rl === 'object' ? { five_hour: pick(rl.five_hour), seven_day: pick(rl.seven_day) } : null;

if (limits && (limits.five_hour || limits.seven_day)) {
  try {
    await fs.mkdir(DIR, { recursive: true });
    const tmp = `${FILE}.${process.pid}.tmp`;
    await fs.writeFile(tmp, JSON.stringify({ capturedAt: new Date().toISOString(), rate_limits: limits }), { mode: 0o600 });
    await fs.rename(tmp, FILE);
  } catch {}
}

const left = (w) => (w ? `${Math.max(0, Math.round(100 - w.used_percentage))}%` : '—');
// System language: '5h', '5 ч', '5 گھنٹے'.
const span = (n, unit) => new Intl.NumberFormat(undefined, { style: 'unit', unit, unitDisplay: 'narrow' }).format(n);
const model = input?.model?.display_name ?? 'Claude';
process.stdout.write(limits ? `${model} · ${span(5, 'hour')} ${left(limits.five_hour)} · ${span(7, 'day')} ${left(limits.seven_day)}` : model);
