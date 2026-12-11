// Request handling and run wiring for a Job, shared by the Durable Object and tests.

import type { Config } from "../env";
import { runChange, runMake } from "../generate";
import type { ModelClient } from "../model";
import { SSE_HEADERS } from "../sse";
import type { JobCore, JobDeps, JobInput, JobRecord } from "./core";

export interface StartBody {
  record: Omit<JobRecord, "status" | "createdAt" | "charged">;
  input: JobInput;
}

export function jobRunner(getClient: () => ModelClient, cfg: Config): JobDeps["run"] {
  return (input, emit, signal) => {
    const deps = { client: getClient(), config: cfg, signal };
    return input.kind === "make"
      ? runMake(input.prompt, emit, deps)
      : runChange({ html: input.html, meta: input.meta, instruction: input.instruction, history: input.history }, emit, deps);
  };
}

/** Internal routes:
 *  POST /start   body StartBody   -> SSE stream (job, status, meta, step, progress, done|error)
 *  GET  /events?device=…           -> SSE replay + live
 *  POST /cancel?device=…           -> {ok, status}: aborts a running job (error "cancelled", no charge)
 */
export async function handleJobFetch(core: JobCore, req: Request): Promise<Response> {
  const url = new URL(req.url);
  if (req.method === "POST" && url.pathname === "/start") {
    const body = (await req.json()) as StartBody;
    await core.start(body.record, body.input);
    return new Response(core.subscribe(), { headers: SSE_HEADERS });
  }
  if (req.method === "GET" && url.pathname === "/events") {
    await core.load();
    const rec = core.record;
    if (!rec || rec.deviceId !== url.searchParams.get("device")) {
      return Response.json({ error: { code: "bad_request", message: "No such job." } }, { status: 404 });
    }
    return new Response(core.subscribe(), { headers: SSE_HEADERS });
  }
  if (req.method === "POST" && url.pathname === "/cancel") {
    const status = await core.cancel(url.searchParams.get("device") ?? "");
    if (!status) return Response.json({ error: { code: "bad_request", message: "No such job." } }, { status: 404 });
    return Response.json({ ok: true, status });
  }
  return new Response("not found", { status: 404 });
}
