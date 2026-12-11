export const SSE_HEADERS: Record<string, string> = {
  "content-type": "text/event-stream; charset=utf-8",
  "cache-control": "no-cache, no-transform",
  "x-accel-buffering": "no",
};

export function sseEvent(name: string, data: unknown): string {
  return `event: ${name}\ndata: ${JSON.stringify(data)}\n\n`;
}

export const SSE_KEEPALIVE = ": keep-alive\n\n";

/** A one-event SSE body for errors raised before a job exists. */
export function sseErrorResponse(status: number, code: string, message: string, extra: Record<string, unknown> = {}): Response {
  return new Response(sseEvent("error", { code, message, ...extra }), { status, headers: SSE_HEADERS });
}
