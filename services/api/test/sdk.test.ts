// Exercises the real @anthropic-ai/sdk streaming path against a mocked HTTP
// transport (no network): request shape, text delta handling, stop reasons, usage.
import { describe, expect, it } from "vitest";
import { sdkModelClient } from "../src/model";
import { runMake } from "../src/generate";
import { SAMPLE_DOC, SAMPLE_OUTPUT, chunks, testConfig } from "./helpers/fakes";

function sse(events: object[]): string {
  return events.map((e) => `event: ${(e as { type: string }).type}\ndata: ${JSON.stringify(e)}\n\n`).join("");
}

function anthropicStream(text: string, opts: { stopReason?: string; fallback?: boolean; iterations?: object[] } = {}) {
  const events: object[] = [
    {
      type: "message_start",
      message: {
        id: "msg_test", type: "message", role: "assistant", model: "claude-opus-5-5", content: [], stop_reason: null, stop_sequence: null,
        usage: { input_tokens: 2100, output_tokens: 1, cache_creation_input_tokens: 0, cache_read_input_tokens: 1800 },
      },
    },
    { type: "content_block_start", index: 0, content_block: { type: "thinking", thinking: "", signature: "" } },
    { type: "content_block_delta", index: 0, delta: { type: "signature_delta", signature: "sig" } },
    { type: "content_block_stop", index: 0 },
  ];
  let idx = 1;
  if (opts.fallback) {
    events.push(
      { type: "content_block_start", index: idx, content_block: { type: "fallback", from: { model: "claude-opus-5-5" }, to: { model: "claude-opus-4-8" } } },
      { type: "content_block_stop", index: idx },
    );
    idx++;
  }
  events.push({ type: "content_block_start", index: idx, content_block: { type: "text", text: "" } });
  for (const c of chunks(text, [37, 113, 5, 260])) events.push({ type: "content_block_delta", index: idx, delta: { type: "text_delta", text: c } });
  events.push(
    { type: "content_block_stop", index: idx },
    {
      type: "message_delta",
      delta: { stop_reason: opts.stopReason ?? "end_turn", stop_sequence: null },
      usage: { input_tokens: 2100, output_tokens: 3500, cache_creation_input_tokens: 0, cache_read_input_tokens: 1800, ...(opts.iterations ? { iterations: opts.iterations } : {}) },
    },
    { type: "message_stop" },
  );
  return sse(events);
}

function mockFetch(body: string, capture: { body?: any; headers?: Headers }) {
  return (async (_url: string | URL | Request, init?: RequestInit) => {
    capture.body = JSON.parse(String(init?.body));
    capture.headers = new Headers(init?.headers);
    return new Response(body, { status: 200, headers: { "content-type": "text/event-stream", "request-id": "req_test" } });
  }) as typeof fetch;
}

describe("SDK model client (mocked transport)", () => {
  it("sends the documented request shape and streams text deltas", async () => {
    const cap: { body?: any; headers?: Headers } = {};
    const client = sdkModelClient("sk-test", { fetch: mockFetch(anthropicStream(SAMPLE_OUTPUT), cap) });
    const events: { e: string; d: any }[] = [];
    const out = await runMake("a paper boat", (e, d) => events.push({ e, d }), { client, config: testConfig });

    expect(cap.body).toMatchObject({
      model: "claude-opus-5-5",
      max_tokens: 64000,
      stream: true,
      output_config: { effort: "low" },
      fallbacks: "default",
      messages: [{ role: "user", content: "a paper boat" }],
    });
    expect(cap.body.system[0].cache_control).toEqual({ type: "ephemeral" });
    expect(cap.body.thinking).toBeUndefined();
    expect(cap.body.temperature).toBeUndefined();
    expect(cap.headers!.get("anthropic-beta")).toContain("server-side-fallback-2026-07-01");

    expect(out.ok).toBe(true);
    if (!out.ok) return;
    expect(out.done.html).toBe(SAMPLE_DOC);
    expect(out.done.usage).toEqual({ inputTokens: 2100, outputTokens: 3500, cacheReadTokens: 1800, cacheWriteTokens: 0 });
    expect(events.filter((x) => x.e === "step")).toHaveLength(3);
  });

  it("concatenates text across a mid-stream server-side fallback and sums usage iterations", async () => {
    const cap = {};
    const its = [
      { type: "message", input_tokens: 2000, output_tokens: 100, cache_read_input_tokens: 0, cache_creation_input_tokens: 0, cache_creation: null, model: "claude-opus-5-5" },
      { type: "fallback_message", input_tokens: 2100, output_tokens: 3400, cache_read_input_tokens: 0, cache_creation_input_tokens: 0, cache_creation: null, model: "claude-opus-4-8" },
    ];
    const client = sdkModelClient("sk-test", { fetch: mockFetch(anthropicStream(SAMPLE_OUTPUT, { fallback: true, iterations: its }), cap) });
    const out = await runMake("boat", () => {}, { client, config: testConfig });
    expect(out.ok).toBe(true);
    if (out.ok) {
      expect(out.done.html).toBe(SAMPLE_DOC);
      expect(out.done.usage).toMatchObject({ inputTokens: 4100, outputTokens: 3500 });
    }
  });

  it("stop_reason refusal → refused; max_tokens → too_large", async () => {
    const r1 = await runMake("x", () => {}, { client: sdkModelClient("k", { fetch: mockFetch(anthropicStream("<curio-meta>{}</curio-meta><!DOC", { stopReason: "refusal" }), {}) }), config: testConfig });
    expect(r1).toMatchObject({ ok: false, code: "refused" });
    const r2 = await runMake("x", () => {}, { client: sdkModelClient("k", { fetch: mockFetch(anthropicStream(SAMPLE_OUTPUT.slice(0, 300), { stopReason: "max_tokens" }), {}) }), config: testConfig });
    expect(r2).toMatchObject({ ok: false, code: "too_large" });
  });

  it("an API error becomes an upstream error", async () => {
    const failing = (async () =>
      new Response(JSON.stringify({ type: "error", error: { type: "invalid_request_error", message: "bad" } }), {
        status: 400,
        headers: { "content-type": "application/json" },
      })) as typeof fetch;
    const r = await runMake("x", () => {}, { client: sdkModelClient("k", { fetch: failing }), config: testConfig });
    expect(r).toMatchObject({ ok: false, code: "upstream" });
  });
});
