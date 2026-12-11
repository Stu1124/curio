import { config, type Config } from "../../src/env";
import type { ModelClient, ModelRequest, ModelResult } from "../../src/model";
import { JobCore, type JobDeps, type JobStorage } from "../../src/job/core";
import { handleJobFetch, jobRunner } from "../../src/job/handler";
import { chargeQuota } from "../../src/quota";

export class MemoryKV {
  data = new Map<string, string>();
  async get(key: string, type?: "json" | "text"): Promise<any> {
    const v = this.data.get(key);
    if (v === undefined) return null;
    return type === "json" ? JSON.parse(v) : v;
  }
  async put(key: string, value: string, _opts?: unknown): Promise<void> {
    this.data.set(key, value);
  }
}

export class MemoryStorage implements JobStorage {
  data = new Map<string, unknown>();
  alarm: number | null = null;
  async get<T>(key: string): Promise<T | undefined> {
    const v = this.data.get(key);
    return v === undefined ? undefined : (structuredClone(v) as T);
  }
  async put(entries: Record<string, unknown>): Promise<void> {
    for (const [k, v] of Object.entries(entries)) this.data.set(k, structuredClone(v));
  }
  async list<T>(prefix: string): Promise<Map<string, T>> {
    const keys = [...this.data.keys()].filter((k) => k.startsWith(prefix)).sort();
    return new Map(keys.map((k) => [k, structuredClone(this.data.get(k)) as T]));
  }
  async deleteAll(): Promise<void> {
    this.data.clear();
  }
  async setAlarm(at: number): Promise<void> {
    this.alarm = at;
  }
}

/** Split text into irregular chunks (deterministic). */
export function chunks(text: string, sizes = [1, 7, 3, 19, 2, 31, 5, 11]): string[] {
  const out: string[] = [];
  let i = 0;
  let k = 0;
  while (i < text.length) {
    const n = sizes[k++ % sizes.length]!;
    out.push(text.slice(i, i + n));
    i += n;
  }
  return out;
}

export interface ScriptedTurn {
  text: string;
  stopReason?: string;
  /** resolve this promise before finishing (lets a test hold the stream open) */
  gate?: Promise<void>;
  /** wait this long between chunks */
  delayMs?: number;
  throws?: Error;
}

/** A ModelClient that plays back scripted turns, one per run() call. */
export class ScriptedModel implements ModelClient {
  calls: ModelRequest[] = [];
  constructor(public turns: ScriptedTurn[]) {}
  async run(req: ModelRequest, onText: (t: string) => void, signal?: AbortSignal): Promise<ModelResult> {
    this.calls.push(req);
    const turn = this.turns[this.calls.length - 1];
    if (!turn) throw new Error("ScriptedModel: no more turns");
    if (turn.throws) throw turn.throws;
    for (const c of chunks(turn.text)) {
      if (signal?.aborted) throw new Error("aborted");
      onText(c);
      if (turn.delayMs) await new Promise((r) => setTimeout(r, turn.delayMs));
    }
    if (turn.gate) await turn.gate;
    return {
      stopReason: turn.stopReason ?? "end_turn",
      usage: { inputTokens: 1000, outputTokens: Math.ceil(turn.text.length / 4), cacheReadTokens: 0, cacheWriteTokens: 0 },
      model: req.model,
      fellBack: false,
    };
  }
}

export const testConfig: Config = config({});

/** A fake DurableObjectNamespace whose objects are JobCores with in-memory storage. */
export class FakeJobNamespace {
  objects = new Map<string, { core: JobCore; storage: MemoryStorage }>();
  private n = 0;
  constructor(private makeDeps: () => Omit<JobDeps, "run" | "charge"> & { model: ModelClient; kv: MemoryKV; cfg?: Config }) {}
  newUniqueId() {
    const hex = (++this.n).toString(16).padStart(64, "0");
    return { toString: () => hex, hex };
  }
  idFromString(s: string) {
    if (!/^[0-9a-f]{64}$/.test(s)) throw new Error("bad id");
    return { toString: () => s, hex: s };
  }
  get(id: { toString(): string }) {
    const key = id.toString();
    let obj = this.objects.get(key);
    if (!obj) {
      const d = this.makeDeps();
      const storage = new MemoryStorage();
      const core = new JobCore(storage, {
        ...d,
        run: jobRunner(() => d.model, d.cfg ?? testConfig),
        charge: (rec) => chargeQuota(d.kv, rec.quotaId ?? rec.deviceId, rec.tier, rec.action, Date.now()),
      });
      obj = { core, storage };
      this.objects.set(key, obj);
    }
    const core = obj.core;
    return {
      fetch: (input: string | Request, init?: RequestInit) =>
        handleJobFetch(core, input instanceof Request ? input : new Request(input, init)),
    };
  }
}

export interface SseEvent {
  event: string;
  data: any;
}

/** Parse a complete SSE body. */
export function parseSse(body: string): SseEvent[] {
  const out: SseEvent[] = [];
  for (const block of body.split("\n\n")) {
    if (!block.trim() || block.startsWith(":")) continue;
    let event = "message";
    let data = "";
    for (const line of block.split("\n")) {
      if (line.startsWith("event: ")) event = line.slice(7);
      else if (line.startsWith("data: ")) data += line.slice(6);
    }
    out.push({ event, data: data ? JSON.parse(data) : null });
  }
  return out;
}

/** Read an SSE stream until `stopWhen` returns true (then cancel), or until it ends. */
export async function readSse(
  body: ReadableStream<Uint8Array>,
  stopWhen: (events: SseEvent[]) => boolean = () => false,
): Promise<SseEvent[]> {
  const reader = body.getReader();
  const dec = new TextDecoder();
  let buf = "";
  const events: SseEvent[] = [];
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    buf += dec.decode(value, { stream: true });
    let i: number;
    while ((i = buf.indexOf("\n\n")) >= 0) {
      const block = buf.slice(0, i + 2);
      buf = buf.slice(i + 2);
      events.push(...parseSse(block));
    }
    if (stopWhen(events)) {
      await reader.cancel();
      break;
    }
  }
  return events;
}

export const SAMPLE_META = {
  title: "Paper Current",
  tagline: "Steer a paper boat down the river",
  kind: "game",
  cover: { palette: ["#F2E8D5", "#1F4E5F", "#E4572E"], pattern: "waves", seed: 4242 },
};

export const SAMPLE_DOC = `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Paper Current</title>
<!-- step: Setting the paper colors -->
<style>html,body{margin:0;height:100%;background:#F2E8D5}</style>
</head>
<body>
<canvas id="c"></canvas>
<!-- step: Drawing the river -->
<script>
const SPEED = 120;
let best = Number(localStorage.getItem('pc.best') || 0);
// $& and $1 must survive patching literally
const re = 'a$&b$1c$$';
<!-- step: Writing the scoring -->
function score(n){ return n * 10; }
</script>
</body>
</html>`;

export const SAMPLE_OUTPUT = `<curio-meta>${JSON.stringify(SAMPLE_META)}</curio-meta>\n${SAMPLE_DOC}\n`;
