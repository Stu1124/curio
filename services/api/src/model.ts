import Anthropic from "@anthropic-ai/sdk";
import type { Effort } from "./env";

export interface Usage {
  inputTokens: number;
  outputTokens: number;
  cacheReadTokens: number;
  cacheWriteTokens: number;
}

export interface ModelResult {
  stopReason: string | null;
  usage: Usage;
  model: string;
  fellBack: boolean;
}

export interface ModelTurn {
  role: "user" | "assistant";
  content: string;
}

export interface ModelRequest {
  model: string;
  effort: Effort;
  system: string;
  messages: ModelTurn[];
  /** label for logging only */
  label: string;
}

/**
 * The one thing the generator needs from Anthropic: stream text deltas, then
 * report stop reason and usage. Tests inject a fake; production uses the SDK.
 */
export interface ModelClient {
  run(req: ModelRequest, onText: (text: string) => void, signal?: AbortSignal): Promise<ModelResult>;
}

export const ZERO_USAGE: Usage = { inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 };

export function addUsage(a: Usage, b: Usage): Usage {
  return {
    inputTokens: a.inputTokens + b.inputTokens,
    outputTokens: a.outputTokens + b.outputTokens,
    cacheReadTokens: a.cacheReadTokens + b.cacheReadTokens,
    cacheWriteTokens: a.cacheWriteTokens + b.cacheWriteTokens,
  };
}

/** Sum every attempt (a server-side fallback reports each hop in usage.iterations). */
export function usageFromMessage(u: Anthropic.Beta.Messages.BetaUsage | undefined | null): Usage {
  if (!u) return { ...ZERO_USAGE };
  const its = u.iterations?.filter(
    (it): it is Anthropic.Beta.Messages.BetaMessageIterationUsage | Anthropic.Beta.Messages.BetaFallbackMessageIterationUsage =>
      it.type === "message" || it.type === "fallback_message",
  );
  if (its && its.length) {
    return its.reduce<Usage>(
      (acc, it) =>
        addUsage(acc, {
          inputTokens: it.input_tokens ?? 0,
          outputTokens: it.output_tokens ?? 0,
          cacheReadTokens: it.cache_read_input_tokens ?? 0,
          cacheWriteTokens: it.cache_creation_input_tokens ?? 0,
        }),
      { ...ZERO_USAGE },
    );
  }
  return {
    inputTokens: u.input_tokens ?? 0,
    outputTokens: u.output_tokens ?? 0,
    cacheReadTokens: u.cache_read_input_tokens ?? 0,
    cacheWriteTokens: u.cache_creation_input_tokens ?? 0,
  };
}

let requestCounter = 0;

/** Production client: official SDK, beta Messages stream with server-side refusal fallback. */
export function sdkModelClient(apiKey: string, opts: { fetch?: typeof fetch; baseURL?: string } = {}): ModelClient {
  const client = new Anthropic({ apiKey, maxRetries: 2, fetch: opts.fetch, baseURL: opts.baseURL });
  return {
    async run(req, onText, signal) {
      requestCounter++;
      const t0 = Date.now();
      console.log(`[anthropic] request #${requestCounter} ${req.label} model=${req.model} effort=${req.effort}`);
      const stream = client.beta.messages.stream(
        {
          model: req.model,
          max_tokens: 64000,
          // Adaptive thinking is the default on this model; `thinking` is omitted on purpose.
          output_config: { effort: req.effort },
          betas: ["server-side-fallback-2026-07-01"],
          fallbacks: "default",
          system: [{ type: "text", text: req.system, cache_control: { type: "ephemeral" } }],
          messages: req.messages.map((m) => ({ role: m.role, content: m.content })),
        },
        { signal },
      );
      let firstText = 0;
      for await (const ev of stream) {
        if (ev.type === "content_block_delta" && ev.delta.type === "text_delta") {
          if (!firstText) firstText = Date.now();
          onText(ev.delta.text);
        }
      }
      const msg = await stream.finalMessage();
      const usage = usageFromMessage(msg.usage);
      const fellBack = msg.content.some((b) => (b as { type: string }).type === "fallback") ||
        !!msg.usage?.iterations?.some((it) => it.type === "fallback_message");
      console.log(
        `[anthropic] done #${requestCounter} ${req.label} stop=${msg.stop_reason} served_by=${msg.model}${fellBack ? " (fallback)" : ""} ` +
          `first_text=${firstText ? ((firstText - t0) / 1000).toFixed(1) + "s" : "-"} total=${((Date.now() - t0) / 1000).toFixed(1)}s ` +
          `in=${usage.inputTokens} out=${usage.outputTokens} cache_read=${usage.cacheReadTokens} cache_write=${usage.cacheWriteTokens}`,
      );
      return { stopReason: msg.stop_reason ?? null, usage, model: msg.model, fellBack };
    },
  };
}
