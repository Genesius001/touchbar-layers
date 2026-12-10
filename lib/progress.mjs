// Turns the tail of an agent transcript into a short, human-readable progress summary:
//   state   working | waiting | done
//   since   ISO time the current task (latest user request) started
//   step    "Step 2 of 4: Build the summary" from the agent's own checklist, if it keeps one
//   now     what it is doing right now, in plain words ("Running tests", "Editing main.swift")
//   note    the agent's latest progress note to the user, first sentence
// No code, commands or file contents are ever returned, only short descriptions.

const clip = (s, n = 90) => {
  const t = String(s ?? '')
    .replace(/<[^>]+>/g, ' ')
    .replace(/```[\s\S]*?```/g, ' ')
    .replace(/[*_`#>]+/g, '')
    .replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
    .replace(/\s+/g, ' ')
    .trim();
  return t.length > n ? t.slice(0, n - 1).trimEnd() + '…' : t;
};
// First sentence, so a long reply becomes one readable line.
const firstSentence = (s, n = 90) => {
  const t = clip(s, 400);
  const m = t.match(/^(.+?[.!?])(\s|$)/);
  return clip(m ? m[1] : t, n);
};
const base = (p) => String(p ?? '').split('/').filter(Boolean).pop() ?? '';

// Plain-words label for a shell command (used when the agent gave no description).
export function describeCommand(cmd) {
  const c = String(cmd ?? '');
  const rules = [
    [/\b(pytest|vitest|jest|mocha|go test|cargo test|swift test|xcodebuild test|node --test|npm (run )?test|pnpm (run )?test|yarn test|bun test)\b/, 'Running tests'],
    [/\bgit (commit)\b/, 'Committing changes'],
    [/\bgit (push)\b/, 'Pushing changes'],
    [/\bgit (pull|fetch|clone)\b/, 'Syncing the repository'],
    [/\bgit (diff|status|log|show)\b/, 'Reviewing changes'],
    [/\b(npm|pnpm|yarn|bun) (i|install|add)\b|\bpip3? install\b|\bbrew install\b|\bpod install\b/, 'Installing dependencies'],
    [/\b(eslint|prettier|ruff|black|swiftlint|lint)\b/, 'Checking code style'],
    [/\b(tsc|build|xcodebuild|swiftc|cargo build|make|gradle|vite build|webpack)\b/, 'Building the project'],
    [/\b(npm|pnpm|yarn) (run )?(dev|start|serve)\b|\bvite\b/, 'Starting the dev server'],
    [/\b(curl|wget)\b/, 'Fetching from the network'],
    [/\b(rg|grep|find|ls|cat|head|tail|sed -n|wc)\b/, 'Looking through files'],
    [/\b(python3?|node|ruby|bash|sh|zsh)\b/, 'Running a script'],
  ];
  for (const [re, label] of rules) if (re.test(c)) return label;
  return 'Running a command';
}

// ---------- Claude Code ----------

function claudeToolLabel(name, input = {}) {
  const n = String(name ?? '');
  switch (n) {
    case 'Bash': return input.description ? clip(input.description, 80) : describeCommand(input.command);
    case 'Read': return `Reading ${base(input.file_path)}`;
    case 'Edit': case 'MultiEdit': return `Editing ${base(input.file_path)}`;
    case 'Write': return `Writing ${base(input.file_path)}`;
    case 'NotebookEdit': return `Editing ${base(input.notebook_path)}`;
    case 'Grep': case 'Glob': return 'Searching the code';
    case 'WebSearch': return input.query ? `Searching the web: ${clip(input.query, 60)}` : 'Searching the web';
    case 'WebFetch': return 'Reading a web page';
    case 'Agent': case 'Task': return input.description ? `Subagent: ${clip(input.description, 70)}` : 'Running a subagent';
    case 'Skill': return input.skill ? `Using the ${input.skill} skill` : 'Using a skill';
    case 'AskUserQuestion': return 'Waiting for your answer';
    case 'ExitPlanMode': return 'Waiting for you to approve the plan';
    case 'Workflow': return 'Running a multi-agent workflow';
  }
  if (/update_plan|TodoWrite/.test(n)) return 'Updating its task list';
  if (/wrap_up/.test(n)) return input.ask ? `Asking you: ${clip(input.ask, 70)}` : 'Wrapping up';
  if (/Claude_Browser|claude-in-chrome/.test(n)) return 'Working in the browser';
  if (/computer-use/.test(n)) return 'Using an app on your Mac';
  if (/claude-artifacts/.test(n)) return 'Publishing an artifact';
  if (/run_in_terminal|read_terminal/.test(n)) return 'Working in the terminal';
  const m = n.match(/^mcp__([^_]+(?:_[^_]+)*)__(.+)$/);
  if (m) return `Using ${m[2].replace(/_/g, ' ')}`;
  return `Using ${n}`;
}
const WAITING_TOOLS = /^(AskUserQuestion|ExitPlanMode)$/;

// A user entry that is the person typing (not a tool result or an injected reminder).
function claudePrompt(o) {
  if (o.type !== 'user' || o.isMeta || o.isSidechain) return null;
  const c = o.message?.content;
  let text = typeof c === 'string' ? c : Array.isArray(c) && !c.some((b) => b.type === 'tool_result')
    ? c.filter((b) => b.type === 'text').map((b) => b.text).join(' ') : null;
  if (!text) return null;
  text = text.replace(/<system-reminder>[\s\S]*?<\/system-reminder>/g, '').trim();
  if (!text || text.startsWith('<') || text.startsWith('[Request interrupted')) return null;
  return text;
}

export function summarizeClaude(lines, nowMs = Date.now()) {
  let since = null, task = null;
  let plan = null;            // [{content, status}]
  const pending = new Map();  // tool_use id -> {name, input}
  let lastTool = null;        // label of the most recent tool call
  let lastToolPending = false;
  let note = null, lastAt = null, endedWithText = false, waitingAsk = null;

  const applyPlan = (name, input = {}) => {
    if (/TodoWrite/.test(name) && Array.isArray(input.todos)) {
      plan = input.todos.map((t) => ({ content: t.content, status: t.status }));
    } else if (Array.isArray(input.items)) {
      plan = input.items.map((t) => ({ content: t.content, status: t.status }));
    } else if (plan) {
      const cur = plan.findIndex((t) => t.status === 'in_progress');
      if (input.advance) {
        if (cur >= 0) plan[cur].status = 'completed';
        const nx = plan.findIndex((t, i) => i > cur && t.status === 'pending');
        if (nx >= 0) plan[nx].status = 'in_progress';
      }
      for (const d of input.done ?? []) if (plan[d - 1]) plan[d - 1].status = 'completed';
      if (input.start && plan[input.start - 1]) {
        plan.forEach((t) => { if (t.status === 'in_progress') t.status = 'pending'; });
        plan[input.start - 1].status = 'in_progress';
      }
    }
  };

  for (const o of lines) {
    if (o.isSidechain) continue;
    if (o.timestamp) lastAt = o.timestamp;
    const prompt = claudePrompt(o);
    if (prompt) { since = o.timestamp ?? since; task = prompt; endedWithText = false; waitingAsk = null; plan = null; continue; }
    const content = o.message?.content;
    if (!Array.isArray(content)) continue;
    if (o.type === 'assistant') {
      for (const b of content) {
        if (b.type === 'tool_use') {
          if (/update_plan|TodoWrite/.test(b.name)) applyPlan(b.name, b.input);
          pending.set(b.id, { name: b.name, input: b.input, at: o.timestamp });
          if (!/update_plan|TodoWrite/.test(b.name)) { lastTool = claudeToolLabel(b.name, b.input); lastToolPending = true; }
          if (/wrap_up/.test(b.name) && b.input?.ask) waitingAsk = clip(b.input.ask, 80);
          endedWithText = false;
        } else if (b.type === 'text' && b.text?.trim()) {
          note = firstSentence(b.text);
          endedWithText = true;
        }
      }
    } else if (o.type === 'user') {
      for (const b of content) {
        if (b.type === 'tool_result' && pending.has(b.tool_use_id)) {
          const t = pending.get(b.tool_use_id);
          pending.delete(b.tool_use_id);
          if (claudeToolLabel(t.name, t.input) === lastTool) lastToolPending = false;
        }
      }
    }
  }

  const open = [...pending.values()].filter((t) => !/update_plan|TodoWrite/.test(t.name));
  const blocking = open.find((t) => WAITING_TOOLS.test(t.name));
  let state = 'working', now, nowSince = lastAt;
  if (blocking) { state = 'waiting'; now = claudeToolLabel(blocking.name, blocking.input); nowSince = blocking.at ?? lastAt; }
  else if (open.length) { now = claudeToolLabel(open[open.length - 1].name, open[open.length - 1].input); nowSince = open[open.length - 1].at ?? lastAt; }
  else if (endedWithText) { state = waitingAsk ? 'waiting' : 'done'; now = waitingAsk ? `Asking you: ${waitingAsk}` : 'Finished its reply'; }
  else now = lastTool && !lastToolPending ? 'Thinking about the next step' : (lastTool ?? 'Thinking');
  // A long-pending ordinary tool with no new activity is most likely waiting on a permission prompt.
  if (state === 'working' && open.length && lastAt && nowMs - Date.parse(lastAt) > 60_000) {
    const t = open[open.length - 1].name;
    if (!/^(Agent|Task|Workflow|Bash)$/.test(t)) { state = 'waiting'; now = `Waiting for permission: ${now}`; }
  }

  let step = null;
  if (plan?.length) {
    const i = plan.findIndex((t) => t.status === 'in_progress');
    const done = plan.filter((t) => t.status === 'completed').length;
    step = i >= 0 ? `Step ${i + 1} of ${plan.length}: ${clip(plan[i].content, 60)}`
      : done === plan.length ? `All ${plan.length} steps done` : null;
  }
  return { state, since, nowSince, openTool: open.length > 0, lastAt, task: task ? firstSentence(task, 70) : null, step, now, note };
}

// ---------- Codex ----------

function codexCommandLabel(item) {
  const parsed = Array.isArray(item?.parsed_cmd) ? item.parsed_cmd : [];
  const p = parsed[0];
  if (p?.type === 'read') return `Reading ${base(p.name ?? p.path)}`;
  if (p?.type === 'search') return 'Searching the code';
  if (p?.type === 'list_files') return 'Looking through files';
  const cmd = Array.isArray(item?.command) ? item.command.join(' ') : item?.command ?? p?.cmd;
  return describeCommand(cmd);
}

export function summarizeCodex(lines) {
  let since = null, task = null, note = null, now = null, working = false, finalMsg = null, nowSince = null, lastAt = null;
  const pending = new Map();
  for (const o of lines) {
    const p = o.payload ?? {};
    if (o.timestamp) lastAt = o.timestamp;
    if (o.type === 'event_msg' && p.type === 'task_started') { working = true; finalMsg = null; since = p.started_at ? new Date(Number(p.started_at) * 1000).toISOString() : o.timestamp ?? since; }
    if (o.type === 'event_msg' && (p.type === 'task_complete' || p.type === 'turn_aborted')) {
      working = false; pending.clear();
      if (p.last_agent_message) finalMsg = firstSentence(p.last_agent_message);
      if (p.type === 'turn_aborted') finalMsg = 'Stopped';
    }
    if (o.type === 'event_msg' && p.type === 'item_completed') {
      const it = p.item ?? {};
      if (it.type === 'UserMessage') {
        const t = (Array.isArray(it.content) ? it.content : []).map((c) => c.text ?? '').join(' ');
        if (t.trim()) task = firstSentence(t, 70);
      } else if (it.type === 'CommandExecution') now = codexCommandLabel(it);
      else if (it.type === 'Extension' && /web/.test(it.kind ?? '')) now = 'Reading the web';
      else if (it.type === 'McpToolCall') now = it.arguments?.completion_summary ? clip(it.arguments.completion_summary, 80) : `Using ${it.tool ?? 'a tool'}`;
    }
    if (o.type === 'response_item') {
      if (p.type === 'message' && p.role === 'assistant' && p.phase === 'commentary') {
        const t = (p.content ?? []).map((c) => c.text ?? '').join(' ');
        if (t.trim()) note = firstSentence(t);
      }
      if (p.type === 'custom_tool_call' || p.type === 'function_call') {
        const src = String(p.input ?? p.arguments ?? '');
        const m = src.match(/cmd\s*:\s*"((?:[^"\\]|\\.)*)"/) || src.match(/"cmd"\s*:\s*"((?:[^"\\]|\\.)*)"/);
        const label = p.name === 'wait' ? 'Waiting for a running command' : m ? describeCommand(m[1]) : `Using ${p.name ?? 'a tool'}`;
        pending.set(p.call_id, { label, at: o.timestamp });
      }
      if (p.type === 'custom_tool_call_output' || p.type === 'function_call_output') pending.delete(p.call_id);
    }
  }
  const open = [...pending.values()];
  nowSince = lastAt;
  if (working && open.length) { now = open[open.length - 1].label; nowSince = open[open.length - 1].at ?? lastAt; }
  else if (working && !now) now = 'Thinking';
  else if (!working) now = finalMsg ? 'Finished its reply' : now;
  return {
    state: working ? 'working' : 'done',
    since, nowSince, openTool: open.length > 0, lastAt, task, step: null,
    now: now ?? 'Thinking',
    note: !working && finalMsg ? finalMsg : note,
  };
}

// Parse JSONL text, dropping a partial first line when reading from the middle of a file.
export function parseTail(text, fromMiddle) {
  const rows = text.split('\n');
  if (fromMiddle) rows.shift();
  const out = [];
  for (const r of rows) { if (!r) continue; try { out.push(JSON.parse(r)); } catch {} }
  return out;
}

// Which providers have a "sessions" tile somewhere in the layout. Nothing is read for the others,
// and with no such tile no transcript is opened at all.
export function sessionProviders(profiles) {
  const out = new Set();
  for (const p of profiles ?? []) for (const it of p?.items ?? []) {
    if (it?.type === 'sessions' && (it.provider === 'claude' || it.provider === 'codex')) out.add(it.provider);
  }
  return out;
}
