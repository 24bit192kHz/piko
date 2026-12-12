import { bindings, defineConfig } from "cf/config";
import * as entrypoint from "./src/index.js" with { type: "cf-worker" };

export default defineConfig({
  worker: {
    name: "piko-crash",
    entrypoint,
    compatibilityDate: "2026-12-01",
    workersDev: false,
    domains: ["piko-crash.24bit.cfd"],
    previewUrls: false,
    // No request logs: client addresses must never be kept.
    observability: { enabled: false },
    env: {
      REPORTS: bindings.r2({ name: "piko-crash-reports" }),
      PER_CLIENT: bindings.rateLimit({ namespace: "7301", simple: { limit: 5, period: 60 } }),
      GLOBAL: bindings.rateLimit({ namespace: "7302", simple: { limit: 300, period: 60 } }),
    },
  },
});
