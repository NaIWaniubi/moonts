import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { createRuntime } from "../web/runtime.mjs";

const module = await WebAssembly.compile(
  await readFile(new URL("../web/main.wasm", import.meta.url)),
);
const runtime = createRuntime(module);

function run(argv) {
  const result = runtime.run(argv);
  assert.ok(
    result.exitCode === null || result.exitCode === 0,
    `WASM exited ${result.exitCode}: ${result.stderr}`,
  );
  return JSON.parse(result.stdout);
}

function writeState(points = 180) {
  const result = run([
    "moonts-web-v2",
    "write",
    String(points),
    "requests",
    "0",
    "1000",
    "50",
    "10",
    "7",
  ]);
  assert.equal(result.protocol, "moonts-web-v2");
  assert.equal(result.command, "write");
  return result;
}

function queryState(state, evalMs = 179000) {
  return run([
    "moonts-web-v2",
    "query",
    state.snapshot_hex,
    state.wal_hex,
    "rate(requests[5s])",
    String(evalMs),
    "5",
  ]);
}

test("old bare demo protocol remains compatible", () => {
  const result = run(["moonts-web", "demo", "12"]);
  assert.equal(result.series.length, 1);
  assert.equal(result.series[0].samples.length, 12);
});

test("old versioned demo and stats protocols remain compatible", () => {
  const demo = run(["moonts-web-v1", "demo", "9"]);
  assert.equal(demo.series[0].samples.length, 9);
  const stats = run(["moonts-web-v1", "stats"]);
  assert.deepEqual(stats, { series: 0, samples: 0 });
});

test("v2 write returns real chunk, compression, and WAL frame metrics", () => {
  const result = writeState();
  assert.equal(result.metrics.sample_count, 180);
  assert.equal(result.metrics.series_count, 1);
  assert.equal(result.metrics.chunk_count, 2);
  assert.equal(result.chunks.length, 2);
  assert.equal(result.chunks[0].samples, 120);
  assert.equal(result.chunks[1].samples, 60);
  assert.ok(Number.isFinite(result.metrics.compression_ratio));
  assert.ok(result.metrics.compression_ratio > 1);
  assert.equal(result.wal.frame_count, 180);
  assert.equal(result.wal.frames.length, 180);
  assert.ok(result.wal.frames.every((frame) => frame.status === "valid"));
  assert.match(result.state.snapshot_hex, /^[0-9a-f]+$/);
  assert.match(result.state.wal_hex, /^[0-9a-f]+$/);
});

test("v2 PromQL query executes in WASM and reports p95", () => {
  const state = writeState().state;
  const result = queryState(state);
  assert.equal(result.protocol, "moonts-web-v2");
  assert.equal(result.command, "query");
  assert.equal(result.series.length, 1);
  assert.equal(result.series[0].samples.length, 1);
  assert.ok(Number.isFinite(result.series[0].samples[0].value));
  assert.equal(result.query.runs, 5);
  assert.equal(result.query.samples_ms.length, 5);
  assert.ok(Number.isFinite(result.query.p95_ms));
  assert.ok(result.query.p95_ms >= 0);
  assert.ok(result.query.p95_ms < 1000, `p95 unit regression: ${result.query.p95_ms} ms`);
  assert.equal(result.metrics.sample_count, 180);
});

test("v2 torn WAL fault is visible before recovery", () => {
  const state = writeState().state;
  const result = run(["moonts-web-v2", "fault", state.snapshot_hex, state.wal_hex, "torn"]);
  assert.equal(result.fault.mode, "torn");
  assert.equal(result.wal.frames.at(-1).status, "truncated");
  assert.ok(result.wal.bytes < writeState().wal.bytes);
  assert.notEqual(result.state.wal_hex, state.wal_hex);
});

test("v2 restart recovers the valid prefix and reports stopped_reason", () => {
  const state = writeState().state;
  const torn = run(["moonts-web-v2", "fault", state.snapshot_hex, state.wal_hex, "torn"]);
  const result = run([
    "moonts-web-v2",
    "recover",
    torn.state.snapshot_hex,
    torn.state.wal_hex,
  ]);
  assert.equal(result.before.sample_count, 180);
  assert.equal(result.after.sample_count, 179);
  assert.equal(result.lost_samples, 1);
  assert.equal(result.stopped_reason, "truncated frame payload");
  assert.equal(result.recovery.accepted_frames, 179);
  assert.equal(result.recovery.rejected_frames, 1);
  assert.ok(result.recovery.timeline.length >= 3);
  assert.equal(result.state.wal_hex, "");
  const queried = queryState(result.state, 178000);
  assert.equal(queried.metrics.sample_count, 179);
});

test("v2 CRC corruption rejects the damaged frame and checkpoints the prefix", () => {
  const state = writeState().state;
  const corrupted = run(["moonts-web-v2", "fault", state.snapshot_hex, state.wal_hex, "crc"]);
  assert.equal(corrupted.wal.frames.at(-1).status, "crc_mismatch");
  const result = run([
    "moonts-web-v2",
    "recover",
    corrupted.state.snapshot_hex,
    corrupted.state.wal_hex,
  ]);
  assert.equal(result.after.sample_count, 179);
  assert.equal(result.stopped_reason, "frame CRC mismatch");
  assert.equal(result.recovery.rejected_frames, 1);
  assert.equal(result.state.wal_hex, "");
});

test("v2 clean recovery preserves every sample and has no stop reason", () => {
  const state = writeState(150).state;
  const result = run(["moonts-web-v2", "recover", state.snapshot_hex, state.wal_hex]);
  assert.equal(result.before.sample_count, 150);
  assert.equal(result.after.sample_count, 150);
  assert.equal(result.lost_samples, 0);
  assert.equal(result.stopped_reason, null);
  assert.equal(result.recovery.rejected_frames, 0);
  assert.equal(result.state.wal_hex, "");
});
