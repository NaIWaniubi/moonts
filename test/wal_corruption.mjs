import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { appendFile, mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";

const root = fileURLToPath(new URL("..", import.meta.url));
const bin = join(root, "_build", "native", "release", "build", "cmd", "main", "main.exe");

function run(args) {
  return spawnSync(bin, args, { encoding: "utf8" });
}

test("insert rejects a damaged WAL without appending a new frame", async () => {
  const db = await mkdtemp(join(tmpdir(), "moonts-wal-corruption-"));
  const wal = join(db, "wal.mtw");

  try {
    const first = run(["insert", "--db", db, "cpu", "0", "1.5", "host=a"]);
    assert.equal(first.status, 0, first.stderr || first.stdout);

    // A torn next frame makes recover_wal stop at the valid prefix. Appending
    // after this byte would create a frame no later recovery can ever reach.
    await appendFile(wal, Buffer.from([0x01]));
    const before = await readFile(wal);

    const rejected = run(["insert", "--db", db, "mem", "1000", "2.5"]);
    assert.notEqual(rejected.status, 0, "insert must fail when the WAL has a damaged tail");
    assert.deepEqual(await readFile(wal), before, "failed insert must not append to the WAL");

    const error = JSON.parse(rejected.stdout);
    assert.match(error.error, /WAL/i);

    const query = run(["query", "--db", db, "cpu", "host=a", "--start", "0", "--end", "2000"]);
    assert.equal(query.status, 0, query.stderr || query.stdout);
    const recovered = JSON.parse(query.stdout);
    assert.equal(recovered.series.length, 1);
    assert.equal(recovered.series[0].samples.length, 1);
    assert.equal(recovered.recovered_wal_entries, 1);
    assert.equal(recovered.wal_stopped_reason, "truncated frame length");

    const repair = run(["recover", "--db", db]);
    assert.equal(repair.status, 0, repair.stderr || repair.stdout);
    assert.equal(JSON.parse(repair.stdout).stats.samples, 1);
    assert.equal((await readFile(wal)).length, 0);

    const retry = run(["insert", "--db", db, "mem", "1000", "2.5"]);
    assert.equal(retry.status, 0, retry.stderr || retry.stdout);
    const afterRepair = run(["stats", "--db", db]);
    assert.equal(afterRepair.status, 0, afterRepair.stderr || afterRepair.stdout);
    assert.equal(JSON.parse(afterRepair.stdout).stats.samples, 2);
  } finally {
    await rm(db, { recursive: true, force: true });
  }
});
