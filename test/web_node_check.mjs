import { readFile } from "node:fs/promises";
import { createRuntime } from "../web/runtime.mjs";

const module = await WebAssembly.compile(await readFile(new URL("../web/main.wasm", import.meta.url)));
const runtime = createRuntime(module);
const result = runtime.run(["moonts-web", "demo", "32"]);
if (result.exitCode !== null && result.exitCode !== 0) {
  throw new Error(`WASM exited ${result.exitCode}: ${result.stderr}`);
}
const parsed = JSON.parse(result.stdout);
if (!parsed.series || parsed.series.length !== 1 || parsed.series[0].samples.length !== 32) {
  throw new Error(`unexpected demo output: ${result.stdout}`);
}
console.log("moonts wasm smoke: 32 samples, 1 series");
