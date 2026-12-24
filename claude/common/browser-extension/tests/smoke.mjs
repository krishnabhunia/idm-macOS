// Tries the built Chromium extension in a real browser, with a small stand-in for the app. Not part of `npm test`: it needs
// Playwright and its Chromium. Run: npm run build && npm run smoke [folder for screenshots]

import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const { chromium } = createRequire(import.meta.url)("playwright");
const extension = fileURLToPath(new URL("../dist/chromium", import.meta.url));
const pictures = process.argv[2] && resolve(process.argv[2]);
const ID = "pnkdgnhdoelbgedijakkehkakgphljff";
const HOST = "io.github.krishnabhunia.mac_internet_files_download_manager";

// The stand-in for helper and app: writes down every message and answers with what `answers.json` says.
const work = await mkdtemp(join(tmpdir(), "extension-smoke-"));
const log = join(work, "log.jsonl"), answers = join(work, "answers.json"), push = join(work, "push.json");
await writeFile(log, "");
await writeFile(join(work, "host.cjs"), `#!${process.execPath}
const fs = require("node:fs");
let data = Buffer.alloc(0);
const send = (message) => {
  const json = Buffer.from(JSON.stringify(message)), size = Buffer.alloc(4);
  size.writeUInt32LE(json.length);
  process.stdout.write(Buffer.concat([size, json]));
};
process.stdin.on("data", (more) => {
  data = Buffer.concat([data, more]);
  while (data.length >= 4 && data.length >= 4 + data.readUInt32LE(0)) {
    const end = 4 + data.readUInt32LE(0), message = JSON.parse(data.subarray(4, end));
    data = data.subarray(end);
    fs.appendFileSync(${JSON.stringify(log)}, JSON.stringify(message) + "\\n");
    const answer = JSON.parse(fs.readFileSync(${JSON.stringify(answers)}))[message.type];
    if (answer) send({ id: message.id, ...answer });
  }
});
process.stdin.on("end", () => process.exit());
setInterval(() => {
  if (!fs.existsSync(${JSON.stringify(push)})) return;
  send(JSON.parse(fs.readFileSync(${JSON.stringify(push)})));
  fs.rmSync(${JSON.stringify(push)});
}, 50);
`, { mode: 0o755 });

const quality = (id, label, size, video) => ({ id, label, container: "mp4", size, sizeIsEstimate: true, source: { hls: { video } } });
const replies = {
  hello: { type: "settings", captures: true, fileTypes: ["zip", "pdf", "mp4"], smallestBytes: 1_000_000, excludedSites: [], showsVideoButton: true },
  download: { type: "accepted" }, links: { type: "accepted" }, downloadMedia: { type: "accepted" },
  media: { type: "mediaFound", media: { id: "11111111-1111-1111-1111-111111111111", title: "Lecture 8: How attention works", isAudio: false, variants: [
    quality("a", "1080p MP4", 1.9e9), quality("b", "720p MP4", 910e6), quality("c", "Audio M4A", 96e6)] } },
};
const setAnswers = (more = {}) => writeFile(answers, JSON.stringify({ ...replies, ...more }));
await setAnswers();

const server = createServer((request, response) => {
  if (request.url === "/") {
    response.setHeader("Set-Cookie", "session=abc; Path=/");
    response.setHeader("Content-Security-Policy", "default-src 'self'; script-src 'unsafe-inline'; style-src 'self'");
    response.setHeader("Content-Type", "text/html; charset=utf-8");
    response.end(`<title>Lecture 8: How attention works</title><h1>Lecture 8</h1><video width="700" height="380"></video>
      <p id="files"><a id="zip" href="/slides-08.zip">slides-08.zip</a> <a href="/notes.pdf">notes.pdf</a> <a href="/list">list</a></p>
      <form method="post" action="/slides-08.zip"><button>Export</button></form><script>fetch("/master.m3u8")</script>`);
  } else if (request.url === "/master.m3u8") {
    response.setHeader("Content-Type", "application/vnd.apple.mpegurl");
    response.end("#EXTM3U\n");
  } else {
    const isTest = request.url.endsWith(".bin");
    response.setHeader("Content-Type", "application/octet-stream");
    response.setHeader("Content-Disposition", "attachment");
    response.end(Buffer.alloc(isTest ? 60 : 2_000_000));
  }
}).listen(0, "127.0.0.1");
await new Promise((done) => { server.once("listening", done); });
const site = `http://127.0.0.1:${server.address().port}`;

const profile = join(work, "profile");
await mkdir(join(profile, "NativeMessagingHosts"), { recursive: true });
await writeFile(join(profile, "NativeMessagingHosts", `${HOST}.json`), JSON.stringify({
  name: HOST, description: "Stand-in", path: join(work, "host.cjs"), type: "stdio", allowed_origins: [`chrome-extension://${ID}/`],
}));
await mkdir(join(profile, "Default"));
await writeFile(join(profile, "Default", "Preferences"), JSON.stringify({ download: { default_directory: join(work, "downloads") } }));

const messages = async (type) => (await readFile(log, "utf8")).split("\n").filter(Boolean).map((line) => JSON.parse(line)).filter((message) => message.type === type);
async function eventually(what, check) {
  for (let tries = 0; tries < 100; tries++) {
    const result = await check();
    if (result) return result;
    await new Promise((done) => { setTimeout(done, 100); });
  }
  throw new Error(`Did not happen: ${what}`);
}

const context = await chromium.launchPersistentContext(profile, {
  channel: "chromium", headless: true, viewport: { width: 1000, height: 640 },
  args: [`--disable-extensions-except=${extension}`, `--load-extension=${extension}`],
});
try {
  const worker = context.serviceWorkers()[0] ?? (await context.waitForEvent("serviceworker"));
  assert.equal(new URL(worker.url()).host, ID);
  const [hello] = await eventually("hello", async () => { const all = await messages("hello"); return all.length && all; });
  console.log("hello:", hello.browser, hello.extensionVersion, "all sites:", hello.allowedOnAllSites);
  const browserDownloads = () => worker.evaluate(() => chrome.downloads.search({}).then((all) => all.map(({ state, url }) => ({ state, url }))));

  const page = await context.newPage();
  // Playwright saves downloads itself, past the extension. This gives them back to the browser.
  await (await context.newCDPSession(page)).send("Browser.setDownloadBehavior", { behavior: "default" });
  await page.goto(site);
  await eventually("media report", async () => (await messages("media")).length);
  await eventually("badge", async () => (await worker.evaluate(async () => chrome.action.getBadgeText({ tabId: (await chrome.tabs.query({ active: true }))[0].id }))) === "1");
  if (pictures) await page.screenshot({ path: join(pictures, "panel.png") });
  await page.mouse.click(700 - 16 - 24 + 8, (await page.locator("video").boundingBox()).y + 16 + 34 + 21);
  assert.equal((await eventually("chosen quality", async () => (await messages("downloadMedia"))[0])).variantID, "a");
  console.log("video panel: ok");

  await page.click("#zip");
  const [download] = await eventually("captured download", async () => { const all = await messages("download"); return all.length && all; });
  assert.equal(download.url, `${site}/slides-08.zip`);
  assert.equal(download.cookies, "session=abc");
  assert.equal(download.page, `${site}/`);
  await eventually("browser's copy gone", async () => (await browserDownloads()).length === 0);
  console.log("accepted download: ok");

  await setAnswers({ download: { type: "declined", reason: "appNotOpen" } });
  await page.click("#zip");
  await eventually("browser keeps the file", async () => (await browserDownloads()).some(({ state }) => state === "complete"));
  if (pictures) await page.screenshot({ path: join(pictures, "note.png") });
  console.log("declined download: ok");

  await setAnswers();
  const before = (await messages("download")).length;
  await page.click("form button");
  await eventually("browser keeps the reply to a form", async () => (await browserDownloads()).filter(({ state }) => state === "complete").length === 2);
  assert.equal((await messages("download")).length, before);
  console.log("form: ok");

  await writeFile(push, JSON.stringify({ type: "returnToBrowser", url: `${site}/slides-08.zip` }));
  await eventually("returned download", async () => (await browserDownloads()).filter(({ state }) => state === "complete").length === 3);
  assert.equal((await messages("download")).length, before);
  console.log("returned to the browser: ok");

  await writeFile(push, JSON.stringify({ type: "testDownload", url: `${site}/test-download.bin` }));
  await eventually("test download", async () => (await messages("download")).some(({ url }) => url.endsWith(".bin")));
  await eventually("test copy gone", async () => (await browserDownloads()).length === 3);
  console.log("test download: ok");

  await page.evaluate(() => getSelection().selectAllChildren(document.querySelector("#files")));
  await page.waitForTimeout(700);
  if (pictures) await page.screenshot({ path: join(pictures, "selected.png") });
  const files = await page.evaluate(() => { const { right, top, height } = getSelection().getRangeAt(0).getBoundingClientRect(); return { x: right, y: top + height / 2 }; });
  await page.mouse.click(Math.min(files.x + 40, 900), files.y + 16);
  const [links] = await eventually("selected links", async () => { const all = await messages("links"); return all.length && all; });
  assert.equal(links.links.length, 3);
  assert.equal(links.selected, true);
  console.log("selected links: ok");

  if (pictures) {
    const tabId = await worker.evaluate(async () => (await chrome.tabs.query({ url: "http://127.0.0.1/*" }))[0].id);
    for (const colorScheme of ["light", "dark"]) {
      const popup = await context.newPage();
      await popup.emulateMedia({ colorScheme });
      await popup.setViewportSize({ width: 320, height: 300 });
      await popup.addInitScript((id) => { chrome.tabs.query = async () => [{ id }]; }, tabId);
      await popup.goto(`chrome-extension://${ID}/popup.html`);
      await popup.waitForSelector("footer");
      await popup.screenshot({ path: join(pictures, `popup-${colorScheme}.png`) });
      await popup.close();
    }
  }
  console.log("Everything works.");
} finally {
  await context.close();
  server.close();
  await rm(work, { recursive: true, force: true });
}
