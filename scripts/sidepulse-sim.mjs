#!/usr/bin/env node
// Runs a LEDS.LED program through SidePulse's own engine (the firmware's parser and animator,
// built to WebAssembly as `sdled.wasm` in inteliwear/sidepulse) and reports what the LEDs show.
//
//   node scripts/sidepulse-sim.mjs <sdled.wasm> <LEDS.LED> [--leds 8] [--ms 3600] [--every 20]
//                                  [--png out.png] [--json]
//
// It prints the parse result, then one row of LED colours per sample. `--png` draws the
// samples as a strip chart: time runs down, one column per LED. Exits 1 on a parse error.
import { readFileSync, writeFileSync } from "node:fs";
import { deflateSync } from "node:zlib";

const args = process.argv.slice(2);
const opt = (name, fallback) => {
  const i = args.indexOf(name);
  return i < 0 ? fallback : args[i + 1];
};
const [wasmPath, programPath] = args.filter((a, i) => !a.startsWith("--") && !args[i - 1]?.startsWith("--"));
if (!wasmPath || !programPath) {
  console.error("usage: sidepulse-sim.mjs <sdled.wasm> <LEDS.LED> [--leds 8] [--ms 3600] [--every 20] [--png out.png] [--json]");
  process.exit(2);
}
const leds = Number(opt("--leds", 8)) === 2 ? 2 : 8;
const total = Number(opt("--ms", 3600));
const every = Number(opt("--every", 20));
const ERRORS = ["ok", "null-input", "too-long", "too-many-lines", "too-many-animation-lines", "syntax",
  "bad-color", "bad-index", "bad-time", "bad-brightness", "bad-repeat", "trailing-input"];

const { instance } = await WebAssembly.instantiate(readFileSync(wasmPath), {});
const x = instance.exports;
const text = readFileSync(programPath);
x.sdled_reset(leds, 0);
const input = new Uint8Array(x.memory.buffer, x.sdled_input_ptr(), 512);
input.fill(0);
input.set(text.subarray(0, 512));
const packed = x.sdled_parse(leds, text.length > 512 ? 513 : text.length, 0);
const result = { ok: (packed & 1) === 1, error: ERRORS[(packed >>> 8) & 255], line: (packed >>> 16) & 255,
  column: (packed >>> 24) & 255, bytes: text.length, lines: text.toString().split("\n").filter(Boolean).length };
console.log(JSON.stringify(result));
if (!result.ok) process.exit(1);

const rows = [];
for (let t = 0; t <= total; t += every) {
  x.sdled_step(leds, t);
  rows.push([...new Uint8Array(x.memory.buffer, x.sdled_output_ptr(), leds * 3)]);
}
if (args.includes("--json")) console.log(JSON.stringify(rows));
else for (const [k, r] of rows.entries()) {
  const hex = [];
  for (let i = 0; i < r.length; i += 3) hex.push(r.slice(i, i + 3).map((v) => v.toString(16).padStart(2, "0")).join(""));
  console.log(String(k * every).padStart(6), hex.join(" "));
}

const png = opt("--png");
if (png) {
  // Each LED a 24 px column with a 4 px gap, each sample a 3 px row.
  const cell = 24, gap = 4, rowH = 3;
  const w = leds * (cell + gap) + gap, h = rows.length * rowH;
  const raw = Buffer.alloc((w * 3 + 1) * h);
  for (let y = 0; y < h; y++) {
    const r = rows[Math.floor(y / rowH)];
    raw[y * (w * 3 + 1)] = 0;
    for (let i = 0; i < leds; i++) {
      for (let dx = 0; dx < cell; dx++) {
        const p = y * (w * 3 + 1) + 1 + (gap + i * (cell + gap) + dx) * 3;
        raw[p] = r[i * 3]; raw[p + 1] = r[i * 3 + 1]; raw[p + 2] = r[i * 3 + 2];
      }
    }
  }
  const crcTable = Array.from({ length: 256 }, (_, n) => {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    return c >>> 0;
  });
  const crc = (buf) => {
    let c = 0xffffffff;
    for (const b of buf) c = crcTable[(c ^ b) & 255] ^ (c >>> 8);
    return (c ^ 0xffffffff) >>> 0;
  };
  const chunk = (type, data) => {
    const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
    const body = Buffer.concat([Buffer.from(type), data]);
    const sum = Buffer.alloc(4); sum.writeUInt32BE(crc(body));
    return Buffer.concat([len, body, sum]);
  };
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 2;
  writeFileSync(png, Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk("IHDR", ihdr),
    chunk("IDAT", deflateSync(raw)), chunk("IEND", Buffer.alloc(0))]));
}
