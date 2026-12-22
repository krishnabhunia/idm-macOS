import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { test } from "node:test";
import { runInNewContext } from "node:vm";
import { startBackground } from "../src/main.js";
import { fakeBrowser, RULES, settle } from "./fake-browser.js";

const APP = "Mac Internet Files Download Manager";

function start(options) {
  const api = fakeBrowser(options);
  startBackground(api);
  return api;
}

const sent = (api, type) => api.calls.sent.filter((message) => message.type === type);
const page = (api, type) => api.calls.toPages.filter((message) => message.type === type);

const found = (more) => ({
  type: "mediaFound",
  media: { id: "M1", title: "Lecture", isAudio: false, variants: [{ id: "v1", label: "1080p MP4", source: { hls: { video: "https://v.example/1080.m3u8" } } }], ...more },
});

function play(api, url, more) {
  api.webRequest.onHeadersReceived.fire({
    url, type: "xmlhttprequest", statusCode: 200, tabId: 1, frameId: 3, initiator: "https://files.example.org",
    responseHeaders: [{ name: "Content-Type", value: "application/vnd.apple.mpegurl" }], ...more,
  });
}

/** Sends a message the way a page or the popup does. */
const ask = (api, message, sender = {}) => new Promise((resolve) => { api.runtime.onMessage.fire(message, sender, resolve); });

test("the right-click menu has the approved wording", async () => {
  const api = start();
  api.runtime.onInstalled.fire();
  await settle();
  assert.deepEqual(api.calls.menu.map(({ title }) => title), [`Download with ${APP}`, "Download selected links", "Download all links on this page…"]);
  assert.ok(api.calls.menu[0].contexts.includes("video"));
});

test("Download with ...: asks the app whatever the rules say", async () => {
  const api = start({ answer: () => ({ type: "accepted" }) });
  api.contextMenus.onClicked.fire({ menuItemId: "download", linkUrl: "https://files.example.org/tiny.txt" }, api.tab);
  await settle();
  const [download] = sent(api, "download");
  assert.equal(download.url, "https://files.example.org/tiny.txt");
  assert.equal(download.askedByUser, true);
  assert.deepEqual(api.calls.downloads, []);
});

test("Download with ...: the browser saves the file when the app is not open", async () => {
  const api = start({ answer: () => ({ type: "declined", reason: "appNotOpen" }) });
  api.contextMenus.onClicked.fire({ menuItemId: "download", srcUrl: "https://files.example.org/a.mp4" }, api.tab);
  await settle();
  assert.deepEqual(api.calls.downloads, ["https://files.example.org/a.mp4"]);
  assert.deepEqual(page(api, "note").map(({ note }) => note), ["savedByBrowser"]);
});

test("links are collected from the clicked frame; cookies only travel when all links share a site", async () => {
  const api = start({ answer: () => ({ type: "accepted" }) });
  api.pageAnswer = ({ type }) => (type === "collectLinks" ? [{ url: "https://a.example/1", text: "1" }, { url: "https://a.example/2", text: "2" }] : undefined);
  api.contextMenus.onClicked.fire({ menuItemId: "selection", frameId: 4 }, api.tab);
  await settle();
  api.pageAnswer = () => [{ url: "https://a.example/1" }, { url: "https://b.example/2" }];
  api.contextMenus.onClicked.fire({ menuItemId: "page", frameId: 0 }, api.tab);
  await settle();
  assert.deepEqual(page(api, "collectLinks").map(({ frameId, selected }) => [frameId, selected]), [[4, true], [0, false]]);
  const [same, mixed] = sent(api, "links");
  assert.equal(same.selected, true);
  assert.equal(same.cookies, "b=2; a=1");
  assert.equal(mixed.links.length, 2);
  assert.equal(mixed.cookies, undefined);
});

test("a stream is reported once, without its own playlists, and shown in its frame", async () => {
  const api = start({ answer: (message) => (message.type === "media" ? found() : undefined) });
  await settle();
  play(api, "https://v.example/master.m3u8");
  play(api, "https://v.example/1080.m3u8");
  play(api, "https://v.example/master.m3u8");
  await settle();
  assert.deepEqual(sent(api, "media").map(({ url, title }) => [url, title]), [["https://v.example/master.m3u8", "Files"]]);
  assert.equal(api.calls.badges[1], "1");
  const shown = page(api, "media").at(-1);
  assert.equal(shown.frameId, 3);
  assert.equal(shown.media[0].id, "M1");
});

test("media is not reported from excluded sites, nor when it is tiny", async () => {
  const api = start({ answer: () => found() });
  await settle();
  play(api, "https://v.example/master.m3u8", { initiator: "https://bank.example.com" });
  play(api, "https://v.example/click.mp3", { type: "media", responseHeaders: [{ name: "content-type", value: "audio/mpeg" }, { name: "content-range", value: "bytes 0-1/9000" }] });
  await settle();
  assert.deepEqual(sent(api, "media"), []);
});

test("without the video button media is still counted", async () => {
  const api = start({ answer: () => found(), rules: { ...RULES, showsVideoButton: false } });
  await settle();
  play(api, "https://v.example/master.m3u8");
  await settle();
  assert.deepEqual(page(api, "media").at(-1).media, []);
  assert.equal(api.calls.badges[1], "1");
});

test("media found while the app was closed is reported when it opens", async () => {
  let isOpen = false;
  const api = start({ answer: () => (isOpen ? found() : { type: "declined", reason: "appNotOpen" }) });
  await settle();
  play(api, "https://v.example/master.m3u8");
  await settle();
  assert.equal((await ask(api, { type: "popup", tabId: 1 })).media.length, 0);
  isOpen = true;
  api.port.onMessage.fire({ type: "settings", ...RULES });
  await settle();
  const popup = await ask(api, { type: "popup", tabId: 1 });
  assert.equal(popup.isOpen, true);
  assert.equal(popup.media[0].title, "Lecture");
});

test("a quality can still be chosen after the app was restarted", async () => {
  let looks = 0;
  const api = start({
    answer: (message) => {
      if (message.type === "media") return found({ id: `M${++looks}` });
      return message.mediaID === "M2" ? { type: "accepted" } : { type: "declined", reason: "invalidMessage" };
    },
  });
  await settle();
  play(api, "https://v.example/master.m3u8");
  await settle();
  await ask(api, { type: "downloadMedia", mediaID: "M1", variantID: "v1" }, { tab: api.tab });
  assert.deepEqual(sent(api, "downloadMedia").map(({ mediaID, variantID }) => [mediaID, variantID]), [["M1", "v1"], ["M2", "v1"]]);
});

test("a new page starts with an empty list", async () => {
  const api = start({ answer: () => found() });
  await settle();
  play(api, "https://v.example/master.m3u8");
  await settle();
  await ask(api, { type: "pageStarted" }, { tab: api.tab, frameId: 5 });
  assert.equal((await ask(api, { type: "popup", tabId: 1 })).media.length, 1, "a frame is not a new page");
  await ask(api, { type: "pageStarted" }, { tab: api.tab, frameId: 0 });
  assert.equal((await ask(api, { type: "popup", tabId: 1 })).media.length, 0);
});

test("other playlists of a stream are not media of their own", async () => {
  const parts = ["low", "french", "subtitles"].map((name) => `https://v.example/${name}.m3u8`);
  for (const media of [{ parts }, { parts, variants: [], problem: "live" }]) {
    const api = start({ answer: (message) => (message.type === "media" ? found(media) : undefined) });
    await settle();
    play(api, "https://v.example/master.m3u8");
    for (const url of parts) play(api, url);
    await settle();
    assert.deepEqual(sent(api, "media").map(({ url }) => url), ["https://v.example/master.m3u8"]);
  }
});

test("a live playlist that is loaded again and again is reported once", async () => {
  const api = start({ answer: () => found({ variants: [], problem: "live" }) });
  await settle();
  for (const query of ["?t=a%2Bb+c", "?t=a%2Bb+c&_HLS_msn=12&_HLS_part=2", "?_HLS_msn=13&t=a%2Bb+c&_HLS_skip=YES"]) play(api, `https://v.example/live.m3u8${query}`);
  play(api, "https://v.example/other.m3u8?_HLS_msn=1");
  await settle();
  assert.deepEqual(sent(api, "media").map(({ url }) => url), ["https://v.example/live.m3u8?t=a%2Bb+c", "https://v.example/other.m3u8"]);
});

test("media the app went away on is not sent again, and the next one is", async () => {
  let isBroken = true;
  const api = start({
    answer: ({ type, id }) => {
      if (type !== "media") return undefined;
      if (!isBroken) return found();
      // What the helper says when the app is gone.
      api.port.onMessage.fire({ type: "declined", id: api.calls.sent[0].id, reason: "appNotOpen" });
      return { type: "declined", id, reason: "appNotOpen" };
    },
  });
  await settle();
  play(api, "https://v.example/broken.m3u8");
  await settle();
  isBroken = false;
  api.port.onMessage.fire({ type: "settings", id: api.calls.sent[0].id, ...RULES });
  play(api, "https://v.example/master.m3u8");
  await settle();
  assert.deepEqual(sent(api, "media").map(({ url }) => url), ["https://v.example/broken.m3u8", "https://v.example/master.m3u8"]);
  assert.equal(api.calls.badges[1], "1");
});

test("the app does not learn the page of media and links from a private window", async () => {
  const api = start({ answer: (message) => (message.type === "media" ? found() : { type: "accepted" }) });
  Object.assign(api.tab, { incognito: true });
  await settle();
  play(api, "https://v.example/master.m3u8");
  play(api, "https://files.example.org/own.m3u8", { initiator: undefined, documentUrl: "https://files.example.org/list" });
  await settle();
  assert.deepEqual(sent(api, "media").map(({ page, referrer }) => [page, referrer]), [[undefined, undefined], [undefined, "https://files.example.org/"]]);
  // The app only uses the cookies when it is told that the links are on the page's own site.
  for (const hosts of [["files.example.org", "files.example.org"], ["a.example", "a.example"], ["files.example.org", "a.example"]]) {
    api.pageAnswer = () => hosts.map((host, number) => ({ url: `https://${host}/${number}` }));
    api.contextMenus.onClicked.fire({ menuItemId: "page", frameId: 0 }, api.tab);
    await settle();
  }
  assert.deepEqual(sent(api, "links").map((list) => list.page), ["https://files.example.org/", undefined, undefined]);
});

test("only a script that came with the page says that a new page started", async () => {
  const code = await readFile(new URL("../src/content.js", import.meta.url), "utf8");
  const messages = (readyState) => {
    const list = [];
    const api = { runtime: { id: "test", sendMessage: async ({ type }) => { list.push(type); }, onMessage: { addListener() {} } } };
    runInNewContext(code, { chrome: api, downloadUI: { css: "" }, addEventListener() {}, document: { readyState, addEventListener() {} } });
    return list;
  };
  assert.deepEqual(messages("loading"), ["pageStarted"]);
  assert.deepEqual(messages("complete"), [], "this one was put into a page that was open already");
});

test("manifests agree with the names the app uses", async () => {
  const read = async (path) => readFile(new URL(path, import.meta.url), "utf8");
  const [chromium, firefox] = await Promise.all(["chromium", "firefox"].map(async (name) => JSON.parse(await read(`../manifests/${name}.json`))));
  const core = "../../../macOS/Sources/DownloadCore";
  const identity = await read(`${core}/Model/AppIdentity.swift`);
  const id = createHash("sha256").update(Buffer.from(chromium.key, "base64")).digest("hex").slice(0, 32)
    .replace(/./g, (digit) => String.fromCharCode(97 + parseInt(digit, 16)));
  assert.ok((await read(`${core}/Bridge/HostManifest.swift`)).includes(`"${id}"`));
  assert.ok(identity.includes(`"${firefox.browser_specific_settings.gecko.id}"`));
  assert.ok(identity.includes(/HOST = ("[^"]+")/.exec(await read("../src/app.js"))[1]));
  assert.equal(chromium.version, firefox.version);
});
