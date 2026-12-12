import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { RULES, TOKEN } from "../src/scrub.js";

const root = new URL("../../../", import.meta.url);
const js = [...RULES, TOKEN].map(([re, to]) => [re.source.replaceAll("\\/", "/"), to]);
const unq = (s) => s.replace(/\\(.)/g, "$1");

function pairs(file, re) {
  return [...readFileSync(new URL(file, root), "utf8").matchAll(re)].map((m) => [unq(m[1]), unq(m[2])]);
}

test("Android rules match the Worker", () => {
  const p = pairs("extensions/twitter/src/main/java/app/morphe/extension/twitter/patches/CrashReports.java", /\{"((?:[^"\\]|\\.)*)", "((?:[^"\\]|\\.)*)"\}/g);
  const tok = readFileSync(new URL("extensions/twitter/src/main/java/app/morphe/extension/twitter/patches/CrashReports.java", root), "utf8").match(/TOKEN = Pattern\.compile\("((?:[^"\\]|\\.)*)"\)/)[1];
  assert.deepEqual([...p, [unq(tok), "<token>"]], js);
});

test("iOS rules match the Worker", () => {
  const src = readFileSync(new URL("ios/Piko/PikoCrash.m", root), "utf8");
  const p = pairs("ios/Piko/PikoCrash.m", /@\[@"((?:[^"\\]|\\.)*)", @"((?:[^"\\]|\\.)*)"\]/g);
  const tok = src.match(/regularExpressionWithPattern:@"(\[A-Za-z0-9_(?:[^"\\]|\\.)*)"/)[1];
  assert.deepEqual([...p, [unq(tok), "<token>"]], js);
});
