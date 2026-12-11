import Anthropic from "@anthropic-ai/sdk";
import type { Config, ErrorCode } from "./env";
import { LIMITS } from "./env";
import { sanitizeMeta, titleFromPrompt, type Meta } from "./meta";
import { addUsage, ZERO_USAGE, type ModelClient, type ModelResult, type ModelTurn, type Usage } from "./model";
import {
  StreamParser,
  extractHtml,
  extractMeta,
  extractPatchBody,
  extractRefusal,
  extractSummary,
  cleanStep,
} from "./parser";
import { applyPatch, parsePatch } from "./patch";
import { MAKE_SYSTEM, makeUserMessage } from "./prompts/make";
import { CHANGE_SYSTEM, changeUserMessage, fullDocumentRetryMessage, type ChangeInput } from "./prompts/change";

export type Emit = (event: string, data: unknown) => void;

export interface DonePayload {
  html: string;
  meta: Meta;
  summary?: string;
  mode?: "full" | "patch" | "patch-then-full";
  usage: Usage;
}

export type Outcome =
  | { ok: true; done: DonePayload }
  | { ok: false; code: ErrorCode; message: string; usage: Usage };

export class GenError extends Error {
  constructor(public code: ErrorCode, message: string) {
    super(message);
  }
}

const PROGRESS_MS = 250;

/** Shared streaming loop: status/meta/step/progress events while one model turn runs. */
async function streamTurn(
  client: ModelClient,
  req: Parameters<ModelClient["run"]>[0],
  emit: Emit,
  state: { chars: number; lastProgress: number; writing: boolean; lastMetaJson: string | null; skipSteps: Set<string>; seed: number; locked?: Meta },
  now: () => number,
  signal?: AbortSignal,
): Promise<{ text: string; result: ModelResult; refusal: string | null }> {
  const parser = new StreamParser();
  let refusal: string | null = null;
  const result = await client.run(
    req,
    (chunk) => {
      if (!state.writing) {
        state.writing = true;
        emit("status", { phase: "writing" });
      }
      state.chars += chunk.length;
      for (const ev of parser.push(chunk)) {
        if (ev.type === "meta") {
          // Identity chosen up front is already on screen; never let it flicker.
          if (state.locked) continue;
          const meta = withSeed(sanitizeMeta(ev.raw), state.seed);
          const j = JSON.stringify(meta);
          if (j !== state.lastMetaJson) {
            state.lastMetaJson = j;
            emit("meta", meta);
          }
        } else if (ev.type === "step") {
          if (!state.skipSteps.has(ev.text)) emit("step", { text: ev.text });
        } else if (ev.type === "refusal") {
          refusal = ev.text;
        }
      }
      const t = now();
      if (t - state.lastProgress >= PROGRESS_MS) {
        state.lastProgress = t;
        emit("progress", { chars: state.chars });
      }
    },
    signal,
  );
  emit("progress", { chars: state.chars });
  return { text: parser.text, result, refusal: refusal ?? extractRefusal(parser.text) };
}

/** Models reuse the same few "random" seeds (42, 4127…), so the server owns the seed:
 *  a fresh one per make, the existing one kept across changes. */
function withSeed(meta: Meta, seed: number): Meta {
  return { ...meta, cover: { ...meta.cover, seed } };
}

function freshSeed(): number {
  const a = new Uint32Array(1);
  crypto.getRandomValues(a);
  return a[0]! % 2147483647;
}

function checkStop(result: ModelResult, refusal: string | null): void {
  if (result.stopReason === "refusal") throw new GenError("refused", "This one can't be made. Try describing it differently.");
  if (refusal) throw new GenError("refused", refusal);
  if (result.stopReason === "max_tokens") throw new GenError("too_large", "That came out too big to finish. Try a smaller idea.");
}

export function validateHtml(html: string | null): string {
  if (!html) throw new GenError("upstream", "The build came back without a document. Try again.");
  if (!/<html[\s>]/i.test(html) || !/<body[\s>]/i.test(html)) {
    throw new GenError("upstream", "The build came back incomplete. Try again.");
  }
  if (new TextEncoder().encode(html).length > LIMITS.htmlBytes) {
    throw new GenError("too_large", "That came out too big. Try a smaller idea.");
  }
  return html;
}

function mapError(e: unknown): { code: ErrorCode; message: string } {
  if (e instanceof GenError) return { code: e.code, message: e.message };
  if (e instanceof Anthropic.APIError) {
    const status = e.status ?? 0;
    console.log(`[anthropic] error status=${status} ${String(e.message).slice(0, 200)}`);
    if (status === 429 || status === 529 || status >= 500) {
      return { code: "upstream", message: "The builder is busy right now. Try again in a minute." };
    }
    return { code: "upstream", message: "The builder rejected the request." };
  }
  console.log(`[generate] unexpected error ${String((e as Error)?.stack ?? e).slice(0, 400)}`);
  return { code: "upstream", message: "Something went wrong while building. Try again." };
}

export interface GenDeps {
  client: ModelClient;
  config: Config;
  now?: () => number;
  signal?: AbortSignal;
}

export async function runMake(prompt: string, emit: Emit, deps: GenDeps): Promise<Outcome> {
  const now = deps.now ?? Date.now;
  const state = {
    chars: 0,
    lastProgress: 0,
    writing: false,
    lastMetaJson: null as string | null,
    skipSteps: new Set<string>(),
    seed: freshSeed(),
    locked: undefined as Meta | undefined,
  };
  let usage = { ...ZERO_USAGE };
  try {
    emit("status", { phase: "thinking" });
    // Fast identity pass (~2s): the cover and title appear while the main model plans.
    if (deps.config.identityModel && deps.client.identity) {
      const raw = await deps.client.identity(deps.config.identityModel, prompt, deps.signal);
      const o = raw && typeof raw === "object" ? (raw as Record<string, unknown>) : null;
      if (o && typeof o.title === "string" && o.title.trim()) {
        const meta = withSeed(sanitizeMeta({ ...o, cover: { palette: o.palette, pattern: o.pattern } }), state.seed);
        state.locked = meta;
        state.lastMetaJson = JSON.stringify(meta);
        emit("meta", meta);
      }
    }
    const turn = await streamTurn(
      deps.client,
      {
        model: deps.config.makeModel,
        effort: deps.config.makeEffort,
        system: MAKE_SYSTEM,
        messages: [{ role: "user", content: makeUserMessage(prompt, state.locked) }],
        label: "make",
      },
      emit,
      state,
      now,
      deps.signal,
    );
    usage = turn.result.usage;
    checkStop(turn.result, turn.refusal);
    emit("status", { phase: "finishing" });
    const html = validateHtml(extractHtml(turn.text));
    const meta = state.locked ?? withSeed(sanitizeMeta(extractMeta(turn.text), titleFromPrompt(prompt)), state.seed);
    if (JSON.stringify(meta) !== state.lastMetaJson) emit("meta", meta);
    return { ok: true, done: { html, meta, mode: "full", usage } };
  } catch (e) {
    return { ok: false, ...mapError(e), usage };
  }
}

function stepsIn(html: string): Set<string> {
  const s = new Set<string>();
  for (const m of html.matchAll(/<!--\s*step:\s*([\s\S]*?)\s*-->/g)) s.add(cleanStep(m[1] ?? ""));
  return s;
}

export async function runChange(input: ChangeInput, emit: Emit, deps: GenDeps): Promise<Outcome> {
  const now = deps.now ?? Date.now;
  const currentMeta = sanitizeMeta(input.meta);
  const state = {
    chars: 0,
    lastProgress: 0,
    writing: false,
    lastMetaJson: JSON.stringify(currentMeta) as string | null,
    // Step markers already in the document show up inside <find> text; don't echo them.
    skipSteps: stepsIn(input.html),
    seed: currentMeta.cover.seed,
  };
  let usage = { ...ZERO_USAGE };
  const userTurn: ModelTurn = { role: "user", content: changeUserMessage({ ...input, meta: currentMeta }) };
  const base = {
    model: deps.config.changeModel,
    effort: deps.config.changeEffort,
    system: CHANGE_SYSTEM,
  };
  try {
    emit("status", { phase: "thinking" });
    const first = await streamTurn(deps.client, { ...base, messages: [userTurn], label: "change" }, emit, state, now, deps.signal);
    usage = addUsage(usage, first.result.usage);
    checkStop(first.result, first.refusal);
    emit("status", { phase: "finishing" });

    const meta = withSeed(sanitizeMeta(extractMeta(first.text) ?? currentMeta, currentMeta.title), state.seed);
    let summary = extractSummary(first.text) ?? undefined;
    const patchBody = extractPatchBody(first.text);

    if (patchBody == null) {
      const html = validateHtml(extractHtml(first.text));
      return { ok: true, done: { html, meta, summary, mode: "full", usage } };
    }

    const parsed = parsePatch(patchBody);
    const applied = parsed.problems.length ? { ok: false as const, problems: parsed.problems } : applyPatch(input.html, parsed.edits);
    if (applied.ok) {
      const html = validateHtml(applied.html);
      return { ok: true, done: { html, meta, summary, mode: "patch", usage } };
    }

    // One retry, asking for the whole document.
    console.log(`[change] patch failed (${applied.problems.length} problems), retrying with full document: ${applied.problems.join(" | ").slice(0, 300)}`);
    emit("step", { text: "Rewriting the whole thing" });
    emit("status", { phase: "writing" });
    const second = await streamTurn(
      deps.client,
      {
        ...base,
        messages: [
          userTurn,
          { role: "assistant", content: first.text.trim() },
          { role: "user", content: fullDocumentRetryMessage(applied.problems) },
        ],
        label: "change-retry",
      },
      emit,
      state,
      now,
      deps.signal,
    );
    usage = addUsage(usage, second.result.usage);
    checkStop(second.result, second.refusal);
    emit("status", { phase: "finishing" });
    const html = validateHtml(extractHtml(second.text));
    const meta2 = withSeed(sanitizeMeta(extractMeta(second.text) ?? meta, currentMeta.title), state.seed);
    summary = extractSummary(second.text) ?? summary;
    return { ok: true, done: { html, meta: meta2, summary, mode: "patch-then-full", usage } };
  } catch (e) {
    return { ok: false, ...mapError(e), usage };
  }
}
