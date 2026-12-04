import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";

const root = new URL("..", import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, "$1");
const bin = join(root, "_build/native/release/build/cmd/main/main.exe");
const db = await mkdtemp(join(tmpdir(), "moonts-cli-"));

function run(args) {
  return execFileSync(bin, args, { encoding: "utf8" });
}

function encodeVarint(value) {
  let remaining = BigInt(value);
  const out = [];
  while (remaining >= 0x80n) {
    out.push(Number((remaining & 0x7fn) | 0x80n));
    remaining >>= 7n;
  }
  out.push(Number(remaining));
  return Buffer.from(out);
}

// Build the deterministic crash fixture "snapshot A + old WAL" without a
// production fault-injection hook. Snapshot v2 stores flag=u8, offset=varint,
// then a 32-byte SHA-256 prefix hash immediately after the 8-byte magic.
async function snapshotWithCheckpoint(snapshotPath, walBytes) {
  const snapshot = await readFile(snapshotPath);
  if (snapshot.subarray(0, 8).toString("ascii") !== "MTSDB002" || snapshot[8] !== 1) {
    throw new Error("recover did not write a checkpointed snapshot");
  }
  let cursor = 9;
  while (snapshot[cursor++] & 0x80) {
    if (cursor > 14) throw new Error("invalid snapshot checkpoint varint");
  }
  const body = snapshot.subarray(cursor + 32);
  const hash = createHash("sha256").update(walBytes).digest();
  return Buffer.concat([snapshot.subarray(0, 9), encodeVarint(walBytes.length), hash, body]);
}

try {
  run(["--help"]);
  run(["insert", "--db", db, "cpu", "0", "1.5", "host=a"]);
  run(["insert", "--db", db, "cpu", "1000", "2.5", "host=a"]);
  const walPath = join(db, "wal.mtw");
  const snapshotPath = join(db, "snapshot.mts");
  const walBeforeRecover = await readFile(walPath);
  const query = JSON.parse(run(["query", "--db", db, "cpu", "host=a", "--start", "0", "--end", "2000"]));
  if (query.series.length !== 1 || query.series[0].samples.length !== 2) throw new Error("query contract failed");
  const rate = JSON.parse(run(["promql", "--db", db, "rate(cpu[3s])", "--eval", "2000"]));
  if (rate.series.length !== 1 || rate.series[0].samples[0].value !== 1) throw new Error("promql contract failed");
  const recovered = JSON.parse(run(["recover", "--db", db]));
  if (recovered.stats.samples !== 2) throw new Error("recover contract failed");
  if ((await readFile(walPath)).length !== 0) throw new Error("recover must truncate the WAL");

  // Crash after snapshot A is durable but before the WAL is truncated. The
  // checkpoint must make replay of the already-snapshotted prefix a no-op.
  await writeFile(snapshotPath, await snapshotWithCheckpoint(snapshotPath, walBeforeRecover));
  await writeFile(walPath, walBeforeRecover);
  const crashWindow = JSON.parse(run(["query", "--db", db, "cpu", "host=a", "--start", "0", "--end", "2000"]));
  if (crashWindow.series.length !== 1 || crashWindow.series[0].samples.length !== 2) {
    throw new Error("checkpoint crash window duplicated samples");
  }
  if (crashWindow.recovered_wal_entries !== 0 || crashWindow.wal_stopped_reason !== null) {
    throw new Error("checkpoint crash window replayed or rejected the old WAL");
  }

  // Crash after snapshot A and WAL truncation but before snapshot B resets the
  // checkpoint to zero. A direct insert must normalize the snapshot first.
  await writeFile(walPath, Buffer.alloc(0));
  run(["insert", "--db", db, "cpu", "2000", "3.5", "host=a"]);
  const afterIntermediateInsert = JSON.parse(run(["query", "--db", db, "cpu", "host=a", "--start", "0", "--end", "3000"]));
  if (afterIntermediateInsert.series.length !== 1 || afterIntermediateInsert.series[0].samples.length !== 3) {
    throw new Error("insert after interrupted recover lost or duplicated samples");
  }
  if (afterIntermediateInsert.recovered_wal_entries !== 1) {
    throw new Error("insert after interrupted recover did not replay only the new frame");
  }

  run(["insert", "--db", db, "cpu", "3000", "4.5", "host=a"]);
  const afterNormalAppend = JSON.parse(run(["query", "--db", db, "cpu", "host=a", "--start", "0", "--end", "4000"]));
  if (afterNormalAppend.series.length !== 1 || afterNormalAppend.series[0].samples.length !== 4) {
    throw new Error("post-recover append contract failed");
  }
  if (afterNormalAppend.recovered_wal_entries !== 2) {
    throw new Error("post-recover append replayed an incorrect frame count");
  }
  console.log("moonts cli contract: insert/query/promql/recover/checkpoint passed");
} finally {
  await rm(db, { recursive: true, force: true });
}
