import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    environment: "node",
    include: ["test/**/*.test.ts"],
    alias: {
      // The Durable Object base class only exists in workerd; tests use JobCore directly.
      "cloudflare:workers": new URL("./test/helpers/cf-workers-stub.ts", import.meta.url).pathname,
    },
  },
});
