// Job logic, independent of the Durable Object runtime so it can be unit-tested
// with in-memory storage. The DO (job/do.ts) is a thin wrapper around this.
//
// - Owns one generation. It runs as its own promise, not tied to any request,
//   so it keeps going when the client disconnects.
// - Persists every event except `progress` (only the latest progress is kept,
//   in memory) and the final result. Values are chunked to stay well under DO
//   per-value limits.
// - Any number of subscribers: each gets a replay of everything so far, then
//   live events. After completion a subscriber gets the replay through `done`.
// - Quota is charged once, when the job completes successfully.
// - Alarm: 30s heartbeat while running (also detects a run lost to eviction),
//   then deletes everything 24h after completion.

import type { ErrorCode } from "../env";
import type { Outcome, Emit } from "../generate";
import type { ChangeInput } from "../prompts/change";
import type { Tier, Action } from "../quota";
import { SSE_KEEPALIVE, sseEvent } from "../sse";

export interface JobStorage {
  get<T = unknown>(key: string): Promise<T | undefined>;
  put(entries: Record<string, unknown>): Promise<void>;
  list<T = unknown>(prefix: string): Promise<Map<string, T>>;
  deleteAll(): Promise<void>;
  setAlarm(at: number): Promise<void>;
}

export type JobInput = { kind: "make"; prompt: string } | ({ kind: "change" } & ChangeInput);

export interface JobRecord {
  id: string;
  deviceId: string;
  /** Whose quota this job counts against: the Pro subscription, else the device (see tier.ts). */
  quotaId?: string;
  tier: Tier;
  action: Action;
  status: "running" | "done" | "error";
  createdAt: number;
  finishedAt?: number;
  charged: boolean;
}

export interface JobDeps {
  run: (input: JobInput, emit: Emit, signal: AbortSignal) => Promise<Outcome>;
  charge: (rec: JobRecord) => Promise<void>;
  now?: () => number;
  /** ms between keep-alive comments */
  keepAliveMs?: number;
  /** a run older than this is aborted */
  maxRunMs?: number;
}

export const HEARTBEAT_MS = 30_000;
export const RETAIN_MS = 24 * 3600_000;
const CHUNK = 64 * 1024;

interface StoredEvent {
  name: string;
  data?: unknown;
  chunks?: number;
}

const pad = (n: number) => String(n).padStart(6, "0");

interface Subscriber {
  write: (s: string) => void;
  close: () => void;
}

export class JobCore {
  record: JobRecord | null = null;
  events: { name: string; data: unknown }[] = [];
  lastProgress: unknown = null;
  private loaded = false;
  private subs = new Set<Subscriber>();
  private writes: Promise<void> = Promise.resolve();
  /** the in-memory run; null after a restart */
  running: Promise<void> | null = null;
  private abort: AbortController | null = null;
  /** set once a successful outcome is being charged and stored */
  private landing = false;
  private now: () => number;

  constructor(private storage: JobStorage, private deps: JobDeps) {
    this.now = deps.now ?? Date.now;
  }

  async load(): Promise<void> {
    if (this.loaded) return;
    this.loaded = true;
    this.record = (await this.storage.get<JobRecord>("job")) ?? null;
    if (!this.record) return;
    const evs = await this.storage.list<StoredEvent>("ev:");
    const out: { name: string; data: unknown }[] = [];
    for (const [key, ev] of evs) {
      if (ev.chunks) {
        const seq = key.slice(3);
        let s = "";
        for (let i = 0; i < ev.chunks; i++) s += (await this.storage.get<string>(`evc:${seq}:${i}`)) ?? "";
        out.push({ name: ev.name, data: JSON.parse(s) });
      } else out.push({ name: ev.name, data: ev.data });
    }
    this.events = out;
  }

  private persist(entries: Record<string, unknown>): Promise<void> {
    this.writes = this.writes.then(() => this.storage.put(entries)).catch((e) => {
      console.log(`[job] storage write failed: ${(e as Error).message}`);
    });
    return this.writes;
  }

  private async putBig(key: string, value: unknown): Promise<void> {
    const s = JSON.stringify(value);
    const entries: Record<string, unknown> = {};
    const n = Math.max(1, Math.ceil(s.length / CHUNK));
    for (let i = 0; i < n; i++) entries[`${key}:${i}`] = s.slice(i * CHUNK, (i + 1) * CHUNK);
    entries[key] = { chunks: n };
    await this.persist(entries);
  }

  private async getBig<T>(key: string): Promise<T | null> {
    const head = await this.storage.get<{ chunks: number }>(key);
    if (!head) return null;
    let s = "";
    for (let i = 0; i < head.chunks; i++) s += (await this.storage.get<string>(`${key}:${i}`)) ?? "";
    return JSON.parse(s) as T;
  }

  private broadcast(chunk: string): void {
    for (const s of this.subs) s.write(chunk);
  }

  private closeAll(): void {
    for (const s of [...this.subs]) s.close();
    this.subs.clear();
  }

  /** Record an event: broadcast live, persist (except progress). */
  emit: Emit = (name, data) => {
    // A cancelled/failed run may still be unwinding; nothing it says after the end is recorded.
    if (this.record && this.record.status !== "running") return;
    if (name === "progress") {
      this.lastProgress = data;
      this.broadcast(sseEvent(name, data));
      return;
    }
    const seq = this.events.length;
    this.events.push({ name, data });
    this.broadcast(sseEvent(name, data));
    const json = JSON.stringify(data);
    if (json.length <= CHUNK) {
      void this.persist({ [`ev:${pad(seq)}`]: { name, data } satisfies StoredEvent });
    } else {
      const n = Math.ceil(json.length / CHUNK);
      const entries: Record<string, unknown> = {};
      for (let i = 0; i < n; i++) entries[`evc:${pad(seq)}:${i}`] = json.slice(i * CHUNK, (i + 1) * CHUNK);
      entries[`ev:${pad(seq)}`] = { name, chunks: n } satisfies StoredEvent;
      void this.persist(entries);
    }
  };

  /** Start the job. Idempotent: a second start for the same id does nothing. */
  async start(rec: Omit<JobRecord, "status" | "createdAt" | "charged">, input: JobInput): Promise<void> {
    await this.load();
    if (this.record) return;
    this.record = { ...rec, status: "running", createdAt: this.now(), charged: false };
    await this.persist({ job: this.record });
    await this.putBig("input", input);
    await this.storage.setAlarm(this.now() + HEARTBEAT_MS);
    this.emit("job", { id: rec.id });
    this.running = this.execute(input);
  }

  private async execute(input: JobInput): Promise<void> {
    this.abort = new AbortController();
    let outcome: Outcome;
    try {
      outcome = await this.deps.run(input, this.emit, this.abort.signal);
    } catch (e) {
      console.log(`[job] run threw: ${(e as Error)?.message}`);
      outcome = { ok: false, code: "upstream", message: "Something went wrong while building. Try again.", usage: { inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 } };
    }
    if (this.record?.status === "running") {
      if (outcome.ok) {
        // From here on the result is landing: cancel() refuses, so a job is never both
        // charged and reported cancelled.
        this.landing = true;
        // Keep the result durably before charging: if the object dies between the charge and
        // `done` being stored, alarm() delivers this instead of failing a job that was paid for.
        await this.putBig("result", outcome.done);
        try {
          await this.deps.charge(this.record);
          this.record.charged = true;
        } catch (e) {
          console.log(`[job] quota charge failed: ${(e as Error).message}`);
        }
        this.finish("done", outcome.done);
      } else {
        this.finish("error", { code: outcome.code, message: outcome.message });
      }
    } // else: already failed by the watchdog or cancelled — never charged.
    await this.writes;
    this.running = null;
  }

  private finish(status: "done" | "error", data: unknown): void {
    if (!this.record || this.record.status !== "running") return;
    this.emit(status, data);
    this.record.status = status;
    this.record.finishedAt = this.now();
    void this.persist({ job: this.record });
    void this.storage.setAlarm(this.record.finishedAt + RETAIN_MS);
    this.closeAll();
  }

  fail(code: ErrorCode, message: string): void {
    if (this.record?.status !== "running") return;
    this.abort?.abort();
    this.finish("error", { code, message });
  }

  /**
   * Stop a running job at the owner's request: abort the model stream and end the job with
   * `error {code:"cancelled"}`. Never charged. Returns the job's status afterwards, or null when
   * there is no such job for this device. A job that already finished (or is landing its result)
   * is left alone.
   */
  async cancel(deviceId: string): Promise<JobRecord["status"] | null> {
    await this.load();
    const rec = this.record;
    if (!rec || rec.deviceId !== deviceId) return null;
    if (rec.status === "running" && !this.landing) {
      // After a restart `landing` is gone; a kept result means it was (or may have been) charged.
      const result = this.running ? null : await this.getBig<unknown>("result");
      if (result) this.finish("done", result);
      else this.fail("cancelled", "Stopped.");
      await this.writes;
    }
    return this.record?.status ?? null;
  }

  async input(): Promise<JobInput | null> {
    return this.getBig<JobInput>("input");
  }

  /** SSE stream: replay everything so far, then live events until done/error. */
  subscribe(): ReadableStream<Uint8Array> {
    const enc = new TextEncoder();
    let sub: Subscriber | null = null;
    let ka: ReturnType<typeof setInterval> | null = null;
    const cleanup = () => {
      if (ka) clearInterval(ka);
      ka = null;
      if (sub) this.subs.delete(sub);
    };
    return new ReadableStream<Uint8Array>({
      start: (controller) => {
        let open = true;
        const write = (s: string) => {
          if (!open) return;
          try {
            controller.enqueue(enc.encode(s));
          } catch {
            open = false;
            cleanup();
          }
        };
        for (const ev of this.events) write(sseEvent(ev.name, ev.data));
        if (this.record?.status !== "running") {
          open = false;
          controller.close();
          return;
        }
        if (this.lastProgress) write(sseEvent("progress", this.lastProgress));
        sub = {
          write,
          close: () => {
            cleanup();
            if (open) {
              open = false;
              try {
                controller.close();
              } catch {}
            }
          },
        };
        this.subs.add(sub);
        ka = setInterval(() => write(SSE_KEEPALIVE), this.deps.keepAliveMs ?? 10_000);
      },
      cancel: () => cleanup(),
    });
  }

  get subscriberCount(): number {
    return this.subs.size;
  }

  async alarm(): Promise<void> {
    await this.load();
    const rec = this.record;
    if (!rec) {
      await this.storage.deleteAll();
      return;
    }
    const now = this.now();
    if (rec.status === "running") {
      if (!this.running) {
        // The object restarted mid-run (eviction or deploy); the stream is gone. If the result
        // was already kept (it may have been charged), deliver it rather than lose it.
        const result = await this.getBig<unknown>("result");
        if (result) {
          console.log(`[job] ${rec.id} restarted while landing; delivering the kept result`);
          this.finish("done", result);
        } else {
          console.log(`[job] ${rec.id} lost its run; marking failed`);
          this.fail("upstream", "The build was interrupted. Try again.");
        }
      } else if (now - rec.createdAt > (this.deps.maxRunMs ?? 10 * 60_000)) {
        this.fail("upstream", "The build took too long. Try again.");
      } else {
        await this.storage.setAlarm(now + HEARTBEAT_MS);
      }
      await this.writes;
      return;
    }
    const until = (rec.finishedAt ?? rec.createdAt) + RETAIN_MS;
    if (now >= until - 1000) {
      await this.writes;
      await this.storage.deleteAll();
      this.record = null;
      this.events = [];
      this.loaded = false;
    } else {
      await this.storage.setAlarm(until);
    }
  }
}
