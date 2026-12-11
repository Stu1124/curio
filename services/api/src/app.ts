import { Hono, type Context } from "hono";
import { LIMITS, config, type Env, type ErrorCode } from "./env";
import { sanitizeMeta } from "./meta";
import { account, checkQuota, rateLimit, type Action } from "./quota";
import { quotaOwner, resolvePlan } from "./tier";
import { sseErrorResponse } from "./sse";
import type { JobInput } from "./job/core";
import type { StartBody } from "./job/handler";
import { PAGE_CSP, notFoundPage, playerPage } from "./web/player";

type C = Context<{ Bindings: Env }>;

const DEVICE_RE = /^[A-Za-z0-9-]{8,128}$/;
const JOB_ID_RE = /^[0-9a-f]{64}$/;
const SHARE_TTL = 90 * 24 * 3600;

const ERROR_STATUS: Record<ErrorCode, number> = {
  bad_request: 400,
  paywall: 402,
  quota: 429,
  refused: 422,
  too_large: 413,
  upstream: 502,
  cancelled: 409,
};

function jsonError(c: C, code: ErrorCode, message: string, extra: Record<string, unknown> = {}) {
  return c.json({ error: { code, message, ...extra } }, ERROR_STATUS[code] as 400);
}

function device(c: C): string | null {
  const d = c.req.header("x-curio-device")?.trim();
  return d && DEVICE_RE.test(d) ? d : null;
}

function clientIp(c: C): string {
  return c.req.header("cf-connecting-ip") || c.req.header("x-real-ip") || "local";
}

async function planOf(c: C) {
  return resolvePlan(
    { entitlement: c.req.header("x-curio-entitlement"), debugTier: c.req.header("x-curio-debug-tier") },
    config(c.env),
    Date.now(),
  );
}

function byteLength(s: string): number {
  return new TextEncoder().encode(s).length;
}

async function readJson(c: C): Promise<Record<string, unknown> | null> {
  try {
    const v = await c.req.json();
    return v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

function baseUrl(c: C): string {
  return (c.env.PUBLIC_BASE_URL || new URL(c.req.url).origin).replace(/\/+$/, "");
}

function randomId(n = 10): string {
  const abc = "abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789";
  const bytes = crypto.getRandomValues(new Uint8Array(n));
  let s = "";
  for (const b of bytes) s += abc[b % abc.length];
  return s;
}

/** Validate, check quota + rate limit, then hand off to a new Job DO and stream it back. */
async function startJob(c: C, action: Action, input: JobInput): Promise<Response> {
  const dev = device(c)!;
  const cfg = config(c.env);
  const now = Date.now();
  if (!(await rateLimit(c.env.QUOTA, clientIp(c), cfg.rateLimitPerMin, now))) {
    return sseErrorResponse(429, "quota", "Too many requests. Wait a minute and try again.");
  }
  const plan = await planOf(c);
  const tier = plan.tier;
  const quotaId = quotaOwner(plan, dev);
  const q = await checkQuota(c.env.QUOTA, cfg, quotaId, tier, action, now);
  if (!q.ok) return sseErrorResponse(ERROR_STATUS[q.code], q.code, q.message, q.resetsAt ? { resetsAt: q.resetsAt } : {});

  const id = c.env.JOB.newUniqueId();
  const stub = c.env.JOB.get(id);
  const body: StartBody = { record: { id: id.toString(), deviceId: dev, quotaId, tier, action }, input };
  return stub.fetch("https://job/start", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  }) as unknown as Response;
}

export function createApp() {
  const app = new Hono<{ Bindings: Env }>();

  app.get("/health", (c) => c.json({ ok: true, time: new Date().toISOString() }));

  app.get("/v1/account", async (c) => {
    const dev = device(c);
    if (!dev) return jsonError(c, "bad_request", "Missing or invalid x-curio-device header.");
    const plan = await planOf(c);
    return c.json(await account(c.env.QUOTA, config(c.env), quotaOwner(plan, dev), plan.tier, Date.now()));
  });

  app.post("/v1/make", async (c) => {
    if (!device(c)) return sseErrorResponse(400, "bad_request", "Missing or invalid x-curio-device header.");
    const body = await readJson(c);
    const prompt = typeof body?.prompt === "string" ? body.prompt.trim() : "";
    if (!prompt) return sseErrorResponse(400, "bad_request", "Describe what you want to make.");
    if (prompt.length > LIMITS.promptChars) {
      return sseErrorResponse(400, "bad_request", `Keep the description under ${LIMITS.promptChars} characters.`);
    }
    return startJob(c, "make", { kind: "make", prompt });
  });

  app.post("/v1/change", async (c) => {
    if (!device(c)) return sseErrorResponse(400, "bad_request", "Missing or invalid x-curio-device header.");
    const body = await readJson(c);
    const html = typeof body?.html === "string" ? body.html : "";
    const instruction = typeof body?.instruction === "string" ? body.instruction.trim() : "";
    const history = Array.isArray(body?.history)
      ? (body!.history as unknown[])
          .filter((h): h is string => typeof h === "string")
          .slice(-LIMITS.historyItems)
          .map((h) => h.slice(0, LIMITS.historyItemChars))
      : [];
    if (!html || !/<html[\s>]/i.test(html)) return sseErrorResponse(400, "bad_request", "Missing the current document.");
    if (byteLength(html) > LIMITS.htmlBytes) return sseErrorResponse(413, "too_large", "This one is too big to change.");
    if (!instruction) return sseErrorResponse(400, "bad_request", "Say what should change.");
    if (instruction.length > LIMITS.instructionChars) {
      return sseErrorResponse(400, "bad_request", `Keep the change under ${LIMITS.instructionChars} characters.`);
    }
    const meta = sanitizeMeta(body?.meta);
    return startJob(c, "change", { kind: "change", html, meta, instruction, history });
  });

  app.get("/v1/jobs/:id", async (c) => {
    const dev = device(c);
    if (!dev) return sseErrorResponse(400, "bad_request", "Missing or invalid x-curio-device header.");
    const id = c.req.param("id");
    if (!JOB_ID_RE.test(id)) return sseErrorResponse(404, "bad_request", "No such job.");
    let stubId;
    try {
      stubId = c.env.JOB.idFromString(id);
    } catch {
      return sseErrorResponse(404, "bad_request", "No such job.");
    }
    const res = (await c.env.JOB.get(stubId).fetch(
      `https://job/events?device=${encodeURIComponent(dev)}`,
    )) as unknown as Response;
    if (res.status === 404) return sseErrorResponse(404, "bad_request", "No such job.");
    return res;
  });

  // Stops a running job: the model stream is aborted, the job ends with error "cancelled",
  // and no quota is charged. Already-finished jobs are left as they are (status says which).
  app.post("/v1/jobs/:id/cancel", async (c) => {
    const dev = device(c);
    if (!dev) return jsonError(c, "bad_request", "Missing or invalid x-curio-device header.");
    const id = c.req.param("id");
    let stubId;
    try {
      if (!JOB_ID_RE.test(id)) throw new Error("bad id");
      stubId = c.env.JOB.idFromString(id);
    } catch {
      return c.json({ error: { code: "bad_request", message: "No such job." } }, 404);
    }
    const res = (await c.env.JOB.get(stubId).fetch(`https://job/cancel?device=${encodeURIComponent(dev)}`, {
      method: "POST",
    })) as unknown as Response;
    if (res.status === 404) return c.json({ error: { code: "bad_request", message: "No such job." } }, 404);
    return c.json((await res.json()) as Record<string, unknown>);
  });

  app.post("/v1/share", async (c) => {
    const dev = device(c);
    if (!dev) return jsonError(c, "bad_request", "Missing or invalid x-curio-device header.");
    const cfg = config(c.env);
    if (!(await rateLimit(c.env.QUOTA, clientIp(c), cfg.rateLimitPerMin, Date.now()))) {
      return jsonError(c, "quota", "Too many requests. Wait a minute and try again.");
    }
    if ((await planOf(c)).tier !== "pro") return jsonError(c, "paywall", "Share links are part of Pro.");
    const body = await readJson(c);
    const html = typeof body?.html === "string" ? body.html : "";
    if (!html || !/<html[\s>]/i.test(html)) return jsonError(c, "bad_request", "Missing the document.");
    if (byteLength(html) > LIMITS.htmlBytes) return jsonError(c, "too_large", "This one is too big to share.");
    const meta = sanitizeMeta(body?.meta);
    const id = randomId();
    await c.env.SHARES.put(`s:${id}`, JSON.stringify({ html, meta, createdAt: new Date().toISOString() }), {
      expirationTtl: SHARE_TTL,
    });
    return c.json({ id, url: `${baseUrl(c)}/p/${id}` });
  });

  app.get("/p/:id", async (c) => {
    const id = c.req.param("id");
    const headers = {
      "content-type": "text/html; charset=utf-8",
      "content-security-policy": PAGE_CSP,
      "x-content-type-options": "nosniff",
      "referrer-policy": "no-referrer",
    };
    const home = c.env.PUBLIC_BASE_URL || "/";
    const raw = /^[A-Za-z0-9]{6,20}$/.test(id) ? await c.env.SHARES.get(`s:${id}`) : null;
    if (!raw) return new Response(notFoundPage(home), { status: 404, headers });
    const { html, meta } = JSON.parse(raw) as { html: string; meta: unknown };
    return new Response(playerPage({ meta: sanitizeMeta(meta), html, homeUrl: home, id }), {
      headers: { ...headers, "cache-control": "public, max-age=300" },
    });
  });

  app.notFound((c) => c.json({ error: { code: "bad_request", message: "Not found." } }, 404));
  app.onError((err, c) => {
    console.log(`[app] ${c.req.method} ${c.req.path} failed: ${err.stack ?? err.message}`);
    return c.json({ error: { code: "upstream", message: "Something went wrong." } }, 500);
  });

  return app;
}
