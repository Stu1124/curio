import { DurableObject } from "cloudflare:workers";
import type { Env } from "../env";
import { config } from "../env";
import { chargeQuota } from "../quota";
import { sdkModelClient, type ModelClient } from "../model";
import { JobCore, type JobStorage } from "./core";
import { handleJobFetch, jobRunner } from "./handler";

function adaptStorage(s: DurableObjectStorage): JobStorage {
  return {
    get: (k) => s.get(k),
    put: (e) => s.put(e),
    list: (prefix) => s.list({ prefix }),
    deleteAll: () => s.deleteAll(),
    setAlarm: (at) => s.setAlarm(at),
  };
}

/** One Durable Object per job id. All logic lives in JobCore (job/core.ts). */
export class Job extends DurableObject<Env> {
  private core: JobCore;
  private client: ModelClient | null = null;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.core = new JobCore(adaptStorage(ctx.storage), {
      run: jobRunner(
        () => (this.client ??= sdkModelClient(env.ANTHROPIC_API_KEY, { baseURL: env.ANTHROPIC_BASE_URL || undefined })),
        config(env),
      ),
      charge: (rec) => chargeQuota(env.QUOTA, rec.quotaId ?? rec.deviceId, rec.tier, rec.action, Date.now()),
    });
  }

  async fetch(req: Request): Promise<Response> {
    return handleJobFetch(this.core, req);
  }

  async alarm(): Promise<void> {
    await this.core.alarm();
  }
}
