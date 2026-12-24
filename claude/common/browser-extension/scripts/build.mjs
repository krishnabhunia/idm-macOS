// Puts the extension together: node scripts/build.mjs [folder]
// Writes <folder>/chromium and <folder>/firefox. Without an argument the folder is dist, next to this script's folder.

import { cp, mkdir, rm, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { join, resolve } from "node:path";
import { icon } from "./icons.mjs";

const root = fileURLToPath(new URL("..", import.meta.url));
const output = resolve(process.argv[2] ?? join(root, "dist"));

for (const browser of ["chromium", "firefox"]) {
  const folder = join(output, browser);
  await rm(folder, { recursive: true, force: true });
  await cp(join(root, "src"), folder, { recursive: true });
  await cp(join(root, "manifests", `${browser}.json`), join(folder, "manifest.json"));
  await mkdir(join(folder, "icons"));
  for (const size of [16, 32, 48, 128]) await writeFile(join(folder, "icons", `${size}.png`), icon(size));
}
console.log(`Built the extension in ${output}`);
