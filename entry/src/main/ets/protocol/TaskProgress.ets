/**
 * Bounded parser for the Host live task-progress snapshot (`GET /mobile-access/tasks`).
 *
 * Mirrors upstream `TaskProgressWidgetModel` / `TaskIslandPolicy`: structural metadata only,
 * explicit bounds, no free text from the agent outside the bounded title, and a stable
 * notification identity that ignores `tool`/`step` so unchanged progress never wakes the lock screen.
 * See upstream docs/TASK_PROGRESS_API.md.
 */
import { JsonObject, parseJsonObject, readNumber, readString } from '../common/Json';

export const TASK_MAX_PAYLOAD_CHARS: number = 64 * 1024;
export const TASK_MAX_PARSED_TASKS: number = 32;
export const TASK_MAX_SESSION_ID_CHARS: number = 128;
export const TASK_MAX_TITLE_CHARS: number = 48;
export const TASK_MAX_TOOL_CHARS: number = 64;
export const TASK_STALE_AFTER_MS: number = 10 * 60 * 1000;

export enum TaskState {
  WAITING = 'waiting',
  RUNNING = 'running',
  FAILED = 'failed',
  CANCELLED = 'cancelled',
  COMPLETED = 'completed',
  IDLE = 'idle'
}

export class TaskItem {
  readonly sessionId: string;
  readonly parentSessionId: string | undefined;
  readonly title: string;
  readonly state: TaskState;
  readonly tool: string | undefined;
  readonly turn: number;
  readonly step: number;
  readonly startedAt: number;
  readonly updatedAt: number;

  constructor(sessionId: string, parentSessionId: string | undefined, title: string, state: TaskState,
    tool: string | undefined, turn: number, step: number, startedAt: number, updatedAt: number) {
    this.sessionId = sessionId;
    this.parentSessionId = parentSessionId;
    this.title = title;
    this.state = state;
    this.tool = tool;
    this.turn = turn;
    this.step = step;
    this.startedAt = startedAt;
    this.updatedAt = updatedAt;
  }
}

export class TaskSnapshot {
  readonly generatedAt: number;
  readonly tasks: TaskItem[];

  constructor(generatedAt: number, tasks: TaskItem[]) {
    this.generatedAt = generatedAt;
    this.tasks = tasks;
  }

  /** Root tasks only: children are part of their parent and must not double-count. */
  roots(): TaskItem[] {
    return this.tasks.filter((task: TaskItem) => task.parentSessionId === undefined);
  }

  counts(): TaskCounts {
    const roots: TaskItem[] = this.roots();
    let waiting: number = 0;
    let running: number = 0;
    let failed: number = 0;
    let completed: number = 0;
    for (const task of roots) {
      if (task.state === TaskState.WAITING) { waiting++; }
      else if (task.state === TaskState.RUNNING) { running++; }
      else if (task.state === TaskState.FAILED) { failed++; }
      else if (task.state === TaskState.COMPLETED) { completed++; }
    }
    return new TaskCounts(waiting, running, failed, completed, roots.length);
  }
}

export class TaskCounts {
  readonly waiting: number;
  readonly running: number;
  readonly failed: number;
  readonly completed: number;
  readonly total: number;

  constructor(waiting: number, running: number, failed: number, completed: number, total: number) {
    this.waiting = waiting;
    this.running = running;
    this.failed = failed;
    this.completed = completed;
    this.total = total;
  }

  active(): boolean {
    return this.waiting > 0 || this.running > 0;
  }
}

function bounded(raw: string | undefined, max: number): string | undefined {
  if (raw === undefined) {
    return undefined;
  }
  let clean: string = '';
  for (let i = 0; i < raw.length && clean.length < max; i++) {
    const code: number = raw.charCodeAt(i);
    clean += code < 0x20 || code === 0x7f ? ' ' : raw.charAt(i);
  }
  return clean.trim();
}

function stateOf(raw: string | undefined): TaskState {
  switch (raw) {
    case 'waiting': return TaskState.WAITING;
    case 'running': return TaskState.RUNNING;
    case 'failed': return TaskState.FAILED;
    case 'cancelled': return TaskState.CANCELLED;
    case 'completed': return TaskState.COMPLETED;
    default: return TaskState.IDLE;
  }
}

function toolName(raw: string | undefined): string | undefined {
  if (raw === undefined || raw.length === 0 || raw.length > TASK_MAX_TOOL_CHARS ||
      !/^[A-Za-z0-9_.:-]+$/.test(raw)) {
    return undefined;
  }
  return raw;
}

/** Returns undefined for an oversized or structurally invalid payload; skips bad rows. */
export function parseTaskSnapshot(raw: string | undefined): TaskSnapshot | undefined {
  if (raw === undefined || raw.length === 0 || raw.length > TASK_MAX_PAYLOAD_CHARS) {
    return undefined;
  }
  const root: JsonObject | undefined = parseJsonObject(raw);
  if (root === undefined || (readNumber(root, 'version') ?? 0) !== 1) {
    return undefined;
  }
  const generatedAt: number = Math.max(0, readNumber(root, 'generatedAt') ?? 0);
  const rawTasks: Object = root['tasks'];
  const tasks: TaskItem[] = [];
  if (Array.isArray(rawTasks)) {
    const list: Object[] = rawTasks as Object[];
    const limit: number = Math.min(list.length, TASK_MAX_PARSED_TASKS);
    for (let i = 0; i < limit; i++) {
      const item: Object = list[i];
      if (typeof item !== 'object' || item === null) {
        continue;
      }
      const obj: JsonObject = item as JsonObject;
      const sessionId: string = (readString(obj, 'sessionId') ?? '').trim();
      if (sessionId.length === 0 || sessionId.length > TASK_MAX_SESSION_ID_CHARS) {
        continue;
      }
      const parentSessionId: string | undefined = bounded(readString(obj, 'parentSessionId'),
        TASK_MAX_SESSION_ID_CHARS);
      const title: string = bounded(readString(obj, 'title'), TASK_MAX_TITLE_CHARS) ?? sessionId.substring(0, 8);
      const updatedAt: number = Math.max(0, readNumber(obj, 'updatedAt') ?? 0);
      const startedRaw: number = Math.max(0, readNumber(obj, 'startedAt') ?? 0);
      tasks.push(new TaskItem(sessionId, parentSessionId && parentSessionId.length > 0 ? parentSessionId : undefined,
        title, stateOf(readString(obj, 'state')), toolName(readString(obj, 'tool')),
        Math.max(0, Math.trunc(readNumber(obj, 'turn') ?? 0)),
        Math.max(0, Math.trunc(readNumber(obj, 'step') ?? 0)),
        startedRaw > 0 ? startedRaw : updatedAt, updatedAt));
    }
  }
  return new TaskSnapshot(generatedAt, tasks);
}

/** Content identity for a posted notification: tool/step changes must not rotate the delete token. */
export function notificationFingerprint(snapshot: TaskSnapshot | undefined, deviceKey?: string): string {
  if (snapshot === undefined) {
    return 'none';
  }
  const parts: string[] = [deviceKey ?? ''];
  const roots: TaskItem[] = snapshot.roots().slice().sort((a: TaskItem, b: TaskItem) =>
    a.sessionId < b.sessionId ? -1 : a.sessionId > b.sessionId ? 1 : 0);
  for (const task of roots) {
    parts.push(task.sessionId, task.title, task.state, String(task.turn), String(task.startedAt));
  }
  return parts.map((p: string) => `${p.length}:${p}`).join(';');
}
