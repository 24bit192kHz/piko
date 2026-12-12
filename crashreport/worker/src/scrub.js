// Redaction rules shared by the Worker. The app clients apply the same rules before upload;
// the Worker applies them again so nothing personal is stored even from an old or modified client.
export const RULES = [
  [/\b[a-z][a-z0-9+.-]{1,15}:\/\/[^\s'"<>)\]]+/gi, "<url>"],
  [/[^\s@<>()'"]+@[^\s@<>()'"]+\.[a-z]{2,}/gi, "<email>"],
  [/(^|[^\w])@\w{1,30}/g, "$1@<user>"],
  [/\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi, "<uuid>"],
  [/(?:\/private)?\/var\/mobile\/[^\s'")]*/g, "<path>"],
  [/\/Users\/[^\s'")]*/g, "<path>"],
  [/\/(?:data\/user\/\d+|data\/data|storage\/emulated\/\d+|sdcard)\/[^\s'")]*/g, "<path>"],
  [/\b0x[0-9a-f]{5,}\b/gi, "0x?"],
  [/\b(?:\d{1,3}\.){3}\d{1,3}\b/g, "<ip>"],
  [/\d{5,}/g, "<n>"],
];
export const TOKEN = [/[A-Za-z0-9_\-+/=]{24,}/g, "<token>"];

export function scrub(s, { tokens = false } = {}) {
  let out = String(s);
  for (const [re, to] of RULES) out = out.replace(re, to);
  if (tokens) out = out.replace(TOKEN[0], TOKEN[1]);
  return out;
}

const VER = /^[A-Za-z0-9 ._,()+-]{1,40}$/;
const FIELDS = ["v", "platform", "app", "piko", "os", "device", "kind", "name", "reason", "frames", "build"];
// A frame inside Piko.dylib as an offset in the dylib: the same for everyone on a build, so kept as is.
export const OWN_FRAME = /^\d{1,3} Piko\.dylib \+0x[0-9a-f]{1,8}$/;
const BUILD = /^(-|[0-9A-F]{32})$/;

// Returns the cleaned report, or a string naming the first problem.
export function clean(r) {
  if (!r || typeof r !== "object" || Array.isArray(r)) return "body";
  for (const k of Object.keys(r)) if (!FIELDS.includes(k)) return "field " + k.slice(0, 20);
  if (r.v !== 1) return "v";
  if (!["ios", "android"].includes(r.platform)) return "platform";
  if (!["exception", "signal", "java"].includes(r.kind)) return "kind";
  for (const k of ["app", "piko", "os", "device"]) if (typeof r[k] !== "string" || !VER.test(r[k])) return k;
  if (typeof r.name !== "string" || r.name.length < 1 || r.name.length > 200) return "name";
  if (r.reason !== undefined && typeof r.reason !== "string") return "reason";
  if (r.build !== undefined && (typeof r.build !== "string" || !BUILD.test(r.build))) return "build";
  if (!Array.isArray(r.frames) || r.frames.length > 64 || r.frames.some((f) => typeof f !== "string")) return "frames";
  return {
    v: 1,
    platform: r.platform,
    app: r.app,
    piko: r.piko,
    os: r.os,
    device: r.device,
    kind: r.kind,
    name: scrub(r.name, { tokens: true }).slice(0, 120),
    reason: scrub((r.reason || "").slice(0, 2000), { tokens: true }).slice(0, 300),
    frames: r.frames.map((f) => (OWN_FRAME.test(f) ? f : scrub(f.slice(0, 400)).replace(/\s+/g, " ").trim().slice(0, 200))),
    ...(r.build ? { build: r.build } : {}),
  };
}
