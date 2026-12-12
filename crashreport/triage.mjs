#!/usr/bin/env node
// triage.mjs [prefix] — download crash reports from the private R2 bucket (via the signed-in `cf` CLI)
// into crashreport/reports/ and print them grouped by signature (name + first Piko/app frame).
// Example: node crashreport/triage.mjs reports/ios/3.11.1-plus.22/
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const cf = (args) => execFileSync("npx", ["--prefix", join(here, "worker"), "cf", ...args], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], maxBuffer: 64 << 20 });
const BUCKET = "piko-crash-reports";
// iOS: "N Piko.dylib +0xOFF" frames → function and source line from that build's dSYM (kept by ios/build-ios.sh).
const SYMS = process.env.PIKO_SYMS || join(process.env.HOME, "test/piko-release/syms/ios");
const symCache = new Map();
function symbolicate(r) {
  const dwarf = r.build && join(SYMS, r.build, "Piko.dylib.dSYM/Contents/Resources/DWARF/Piko.dylib");
  return r.frames.map((f, i) => {
    const m = f.match(/^(\d+) Piko\.dylib \+0x([0-9a-f]+)$/);
    if (!m || !dwarf || !existsSync(dwarf)) return f;
    const addr = (parseInt(m[2], 16) - (i > 0 ? 1 : 0)).toString(16);
    const key = r.build + addr;
    if (!symCache.has(key)) {
      try {
        const [fn, loc] = execFileSync("llvm-symbolizer", ["--obj=" + dwarf, "0x" + addr], { encoding: "utf8" }).split("\n");
        symCache.set(key, `${fn} (${(loc || "").replace(/^.*\/piko-ios\//, "")})`);
      } catch {
        symCache.set(key, null);
      }
    }
    return symCache.get(key) ? `${m[1]} Piko.dylib ${symCache.get(key)}` : f;
  });
}
const out = join(here, "reports");
const root = here; // keys already start with reports/
const prefix = process.argv[2] || "reports/";

let cursor = "", keys = [];
do {
  const page = JSON.parse(cf(["r2", "objects", "list", "--bucket-name", BUCKET, "--prefix", prefix, ...(cursor ? ["--cursor", cursor] : [])]).replace(/^[^[{]*/, ""));
  const items = Array.isArray(page) ? page : page.result || page.objects || [];
  keys.push(...items.map((o) => o.key));
  cursor = page.cursor || page.result_info?.cursor || "";
} while (cursor);

for (const k of keys) {
  const f = join(root, k);
  if (existsSync(f)) continue;
  mkdirSync(dirname(f), { recursive: true });
  writeFileSync(f, cf(["r2", "objects", "get", k, "--bucket-name", BUCKET]));
}

const walk = (d) => readdirSync(d, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(join(d, e.name)) : [join(d, e.name)]));
const groups = new Map();
for (const f of existsSync(out) ? walk(out) : []) {
  if (!f.slice(root.length + 1).startsWith(prefix)) continue;
  const r = JSON.parse(readFileSync(f, "utf8"));
  r.frames = symbolicate(r);
  const top = r.frames.find((x) => /Piko|piko|Twitter|T1|app\.morphe|com\.twitter/.test(x)) || r.frames[0] || "";
  const sig = `${r.platform} ${r.name} | ${top}`;
  const g = groups.get(sig) || { n: 0, versions: new Set(), devices: new Set(), last: "", sample: f };
  g.n++, g.versions.add(r.piko), g.devices.add(`${r.device} ${r.os}`), (g.last = r.day > g.last ? r.day : g.last);
  groups.set(sig, g);
}
console.log(`${keys.length} reports in bucket under ${prefix}\n`);
for (const [sig, g] of [...groups].sort((a, b) => b[1].n - a[1].n))
  console.log(`${String(g.n).padStart(4)}  ${sig}\n      piko ${[...g.versions].join(", ")} · ${[...g.devices].slice(0, 4).join(", ")} · last ${g.last}\n      ${g.sample}\n`);
