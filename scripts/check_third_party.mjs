import { readdir, readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";

const root = fileURLToPath(new URL("../", import.meta.url));
const required = [
  "LICENSE",
  "NOTICE",
  "THIRD_PARTY_NOTICES.md",
  "web/LICENSE-APACHE-2.0.txt",
  "web/NOTICE",
  "web/THIRD_PARTY_NOTICES.md",
  "web/main.wasm",
];

for (const relative of required) {
  try {
    await readFile(path.join(root, relative));
  } catch {
    throw new Error(`missing required distribution file: ${relative}`);
  }
}

const copies = [
  ["LICENSE", "web/LICENSE-APACHE-2.0.txt"],
  ["NOTICE", "web/NOTICE"],
  ["THIRD_PARTY_NOTICES.md", "web/THIRD_PARTY_NOTICES.md"],
];
for (const [source, staged] of copies) {
  const left = await readFile(path.join(root, source), "utf8");
  const right = await readFile(path.join(root, staged), "utf8");
  if (left !== right) throw new Error(`staged copy differs: ${staged}`);
}

async function packageFiles(dir) {
  const out = [];
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out.push(...await packageFiles(full));
    else if (entry.name === "moon.pkg") out.push(full);
  }
  return out;
}

const notices = await readFile(path.join(root, "THIRD_PARTY_NOTICES.md"), "utf8");
const modules = new Set();
for (const file of [...await packageFiles(path.join(root, "src")), ...await packageFiles(path.join(root, "cmd"))]) {
  const text = await readFile(file, "utf8");
  for (const match of text.matchAll(/"(moonbitlang\/(?:core|x|async)\/[A-Za-z0-9_./-]+)"/g)) {
    modules.add(match[1]);
  }
}
for (const module of modules) {
  if (!notices.includes(`\`${module}\``) && !notices.includes(`\`${module.split("/").slice(0, 2).join("/")}\``)) {
    throw new Error(`third-party module is not documented: ${module}`);
  }
}

console.log(`moonts third-party check: passed; ${modules.size} modules documented; staged notices match`);
