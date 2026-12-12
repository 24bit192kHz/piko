import { clean } from "./scrub.js";

const MAX = 32 * 1024;
const PATH = "/v1/crash";

function res(status) {
  return new Response(null, { status, headers: { "cache-control": "no-store" } });
}

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    if (url.pathname !== PATH) return res(404);
    if (req.method !== "POST") return res(405);
    if (req.headers.get("x-piko-crash") !== "1") return res(403);
    if (!(req.headers.get("content-type") || "").startsWith("application/json")) return res(415);
    if (Number(req.headers.get("content-length") || 0) > MAX) return res(413);

    // The address is used only as a rate-limit key here; it is never logged or stored.
    const ip = req.headers.get("cf-connecting-ip") || "none";
    const [mine, all] = await Promise.all([env.PER_CLIENT.limit({ key: ip }), env.GLOBAL.limit({ key: "all" })]);
    if (!mine.success || !all.success) return res(429);

    const text = await req.text();
    if (text.length > MAX) return res(413);
    let body;
    try {
      body = JSON.parse(text);
    } catch {
      return res(400);
    }
    const report = clean(body);
    if (typeof report === "string") return res(400);

    const day = new Date().toISOString().slice(0, 10);
    const key = `reports/${report.platform}/${report.piko.replace(/[^\w.-]/g, "_")}/${day}/${crypto.randomUUID()}.json`;
    await env.REPORTS.put(key, JSON.stringify({ ...report, day }), {
      httpMetadata: { contentType: "application/json" },
    });
    return res(204);
  },
};
