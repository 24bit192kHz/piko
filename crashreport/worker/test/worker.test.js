import test from "node:test";
import assert from "node:assert/strict";
import worker from "../src/index.js";
import { scrub, clean } from "../src/scrub.js";

const base = { v: 1, platform: "ios", app: "12.50", piko: "3.11.1.21", os: "18.5", device: "iPhone16,2", kind: "exception", name: "NSRangeException", reason: "index 3 beyond bounds", frames: ["0 CoreFoundation 0x00000001a2b3c4d5 __exceptionPreprocess + 164"] };

function env(allow = true) {
  const put = [];
  return {
    put,
    REPORTS: { put: async (k, v) => put.push([k, JSON.parse(v)]) },
    PER_CLIENT: { limit: async () => ({ success: allow }) },
    GLOBAL: { limit: async () => ({ success: true }) },
  };
}
function req(body, h = {}, path = "/v1/crash") {
  const b = typeof body === "string" ? body : JSON.stringify(body);
  return new Request("https://x.test" + path, { method: "POST", body: b, headers: { "content-type": "application/json", "x-piko-crash": "1", "cf-connecting-ip": "203.0.113.9", ...h } });
}

test("scrub removes personal data", () => {
  const s = scrub("user @jack mail a.b@ex.com url https://x.com/jack/status/1844066291625361812 id 1844066291625361812 path /var/mobile/Containers/Data/Application/0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0/Documents/x ip 10.1.2.3 addr 0x00000001a2b3c4d5 /data/user/0/com.twitter.android/cache/a", { tokens: true });
  for (const bad of ["jack", "a.b@ex.com", "1844066291625361812", "0F1E2D3C", "10.1.2.3", "a2b3c4d5", "com.twitter.android"]) assert.ok(!s.includes(bad), bad + " in " + s);
  assert.match(s, /@<user>/);
  assert.equal(scrub("tok eyJhbGciOiJIUzI1NiJ9abcdefghijkl", { tokens: true }), "tok <token>");
  assert.equal(scrub("$s7Twitter14TimelineViewC7refreshyyFTf4nd_n"), "$s7Twitter14TimelineViewC7refreshyyFTf4nd_n");
});

test("clean validates and strips", () => {
  assert.equal(typeof clean(base), "object");
  assert.equal(clean({ ...base, extra: 1 }), "field extra");
  assert.equal(clean({ ...base, platform: "web" }), "platform");
  assert.equal(clean({ ...base, device: "Jack's iPhone!" }), "device");
  assert.equal(clean({ ...base, frames: Array(65).fill("x") }), "frames");
  assert.equal(clean({ ...base, reason: "y".repeat(5000) }).reason.length <= 300, true);
});

test("stores a clean report and no address", async () => {
  const e = env();
  const r = await worker.fetch(req({ ...base, reason: "bad @someone 1234567890" }), e);
  assert.equal(r.status, 204);
  assert.equal(e.put.length, 1);
  const [k, v] = e.put[0];
  assert.match(k, /^reports\/ios\/3\.11\.1\.21\/\d{4}-\d\d-\d\d\/[0-9a-f-]{36}\.json$/);
  assert.equal(v.reason, "bad @<user> <n>");
  assert.equal(v.frames[0], "0 CoreFoundation 0x? __exceptionPreprocess + 164");
  assert.ok(!JSON.stringify(v).includes("203.0.113.9"));
});

test("keeps Piko offsets and build id", () => {
  const r = clean({ ...base, build: "5C888A4A904E3F4A84815D707967B467", frames: ["3 Piko.dylib +0x107644", "4 Piko.dylib +0x107644 extra 1234567"] });
  assert.equal(r.build, "5C888A4A904E3F4A84815D707967B467");
  assert.equal(r.frames[0], "3 Piko.dylib +0x107644");
  assert.equal(r.frames[1], "4 Piko.dylib +0x? extra <n>");
  assert.equal(clean({ ...base, build: "nope" }), "build");
});

test("rejects bad requests", async () => {
  const e = env();
  assert.equal((await worker.fetch(req(base, {}, "/"), e)).status, 404);
  assert.equal((await worker.fetch(new Request("https://x.test/v1/crash"), e)).status, 405);
  assert.equal((await worker.fetch(req(base, { "x-piko-crash": "" }), e)).status, 403);
  assert.equal((await worker.fetch(req("{bad"), e)).status, 400);
  assert.equal((await worker.fetch(req("x".repeat(40000)), e)).status, 413);
  assert.equal((await worker.fetch(req(base), env(false))).status, 429);
  assert.equal(e.put.length, 0);
});
