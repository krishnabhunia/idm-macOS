import assert from "node:assert/strict";
import { test } from "node:test";
import { startBackground } from "../src/main.js";
import { determine, fakeBrowser, receiveHeaders, RULES, settle } from "./fake-browser.js";

const accepts = (message) => (message.type === "download" ? { type: "accepted" } : undefined);
const declines = (reason) => () => ({ type: "declined", reason });

function start(options, background) {
  const api = fakeBrowser(options);
  startBackground(api, background);
  return api;
}

const sent = (api, type) => api.calls.sent.filter((message) => message.type === type);
const notes = (api) => api.calls.toPages.filter(({ type }) => type === "note").map(({ note }) => note);

test("the first message is hello", async () => {
  const api = start();
  await settle();
  const [hello] = api.calls.sent;
  assert.equal(hello.type, "hello");
  assert.equal(hello.browser, "Chrome");
  assert.equal(hello.extensionVersion, "1.0.0");
  assert.equal(hello.allowedOnAllSites, true);
});

test("Chrome: an accepted download is handed over with its own cookies, then dropped by the browser", async () => {
  const api = start({ answer: accepts });
  await determine(api);
  const [download] = sent(api, "download");
  assert.equal(download.url, "https://files.example.org/a.zip");
  assert.equal(download.fileName, "a.zip");
  assert.equal(download.size, 5_000_000);
  assert.equal(download.page, "https://files.example.org/list");
  assert.equal(download.askedByUser, false);
  assert.equal(download.cookies, "b=2; a=1");
  assert.deepEqual(api.calls.cookieRequests, [{ url: "https://files.example.org/a.zip", storeId: "0" }]);
  assert.deepEqual([api.calls.cancelled, api.calls.erased], [[5], [5]]);
});

test("cookies never reach storage", async () => {
  const saved = { local: {}, session: {} };
  const api = start({ answer: accepts, saved });
  await determine(api);
  assert.ok(!JSON.stringify(saved).includes("b=2"));
});

for (const [reason, note] of [["appNotOpen", ["savedByBrowser"]], ["onlyBrowserCanFetch", ["onlyBrowser"]], ["leftToBrowser", []]]) {
  test(`Chrome: the browser keeps a download declined with ${reason}`, async () => {
    const api = start({ answer: declines(reason) });
    await determine(api);
    assert.deepEqual(api.calls.cancelled, []);
    assert.deepEqual(notes(api), note);
  });
}

test("Chrome: without an answer the browser goes on in time", async () => {
  const api = start({}, { holdMs: 40 });
  assert.ok(await determine(api) < 1000);
  assert.deepEqual(api.calls.cancelled, []);
});

for (const [state, cancelled] of [["in_progress", [5]], ["complete", []]]) {
  test(`Chrome: a late "accepted" and a browser copy that is ${state}`, async () => {
    const api = start({ answer: async (message) => { await settle(60); return accepts(message); } }, { holdMs: 20 });
    api.downloadState = state;
    await determine(api);
    assert.deepEqual(api.calls.cancelled, []);
    await settle(100);
    assert.deepEqual(api.calls.cancelled, cancelled);
  });
}

test("Chrome: a lost connection leaves the file to the browser, and the next download connects again", async () => {
  const api = start({ answer: () => { api.port.onDisconnect.fire(api.port); } });
  await determine(api);
  assert.deepEqual(notes(api), ["savedByBrowser"]);
  assert.deepEqual(api.calls.cancelled, []);
  await determine(api);
  assert.equal(sent(api, "hello").length, 2);
});

test("nothing is taken before the app was ever connected", async () => {
  const api = start({ isInstalled: false, rules: undefined, answer: accepts });
  api.runtime.connectNative = () => { throw new Error("no such host"); };
  await determine(api);
  assert.deepEqual(api.calls.cancelled, []);
  assert.deepEqual(notes(api), []);
});

test("rules survive a restart of the browser, marks survive a stopped service worker", async () => {
  const saved = { local: {}, session: {} };
  const first = start({ saved });
  await settle();
  first.port.onMessage.fire({ type: "returnToBrowser", url: "https://files.example.org/a.zip" });
  await settle();
  assert.deepEqual(first.calls.downloads, ["https://files.example.org/a.zip"]);

  const second = start({ saved, answer: accepts });
  await determine(second);
  assert.deepEqual(sent(second, "download"), [], "the app gave this one back");
  await determine(second);
  assert.equal(sent(second, "download").length, 1, "but only once");
  assert.deepEqual(saved.local.rules, RULES);
});

test("new rules apply at once", async () => {
  const api = start({ answer: accepts });
  await settle();
  api.port.onMessage.fire({ type: "settings", ...RULES, fileTypes: ["iso"] });
  await determine(api);
  assert.deepEqual(sent(api, "download"), []);
});

test("Chrome: the reply to a form stays in the browser, but a file it leads to does not", async () => {
  const api = start({ answer: accepts });
  await settle();
  const form = "https://files.example.org/export";
  api.webRequest.onBeforeRequest.fire({ url: form, method: "POST" });
  await determine(api, { url: form, filename: "a.pdf" });
  assert.deepEqual(notes(api), ["onlyBrowser"]);
  assert.deepEqual(sent(api, "download"), []);

  const result = "https://files.example.org/result/a.pdf";
  api.webRequest.onBeforeRequest.fire({ url: form, method: "POST" });
  api.webRequest.onBeforeRequest.fire({ url: result, method: "GET" });
  await determine(api, { url: form, finalUrl: result, filename: "a.pdf" });
  assert.equal(sent(api, "download")[0].url, result);
});

test("Chrome: a private download uses the private cookies and shows nothing in an ordinary tab", async () => {
  const api = start({ answer: declines("appNotOpen") });
  await determine(api, { incognito: true });
  assert.equal(api.calls.cookieRequests[0].storeId, "1");
  assert.deepEqual(notes(api), []);
});

test("Chrome: a test download goes through although no rule fits it", async () => {
  const api = start({ answer: accepts });
  await settle();
  const url = "http://127.0.0.1:4000/x/test-download.bin";
  api.port.onMessage.fire({ type: "testDownload", url });
  await settle();
  assert.deepEqual(api.calls.downloads, [url]);
  await determine(api, { url, filename: "test-download.bin", fileSize: 60 });
  assert.equal(sent(api, "download")[0].url, url);
  assert.deepEqual(api.calls.cancelled, [5]);
});

test("Firefox: an accepted download is cancelled before it starts", async () => {
  const api = start({ firefox: true, answer: accepts });
  const answer = await receiveHeaders(api, { headers: { "content-disposition": 'attachment; filename="b.zip"' }, cookieStoreId: "firefox-container-2" });
  assert.deepEqual(answer, { cancel: true });
  const [download] = sent(api, "download");
  assert.equal(download.fileName, "b.zip");
  assert.equal(download.size, 5_000_000);
  assert.equal(download.referrer, "https://files.example.org/list");
  assert.equal(api.calls.cookieRequests[0].storeId, "firefox-container-2");
  assert.deepEqual(api.calls.removedTabs, []);
});

test("Firefox: everything else goes on untouched", async () => {
  const api = start({ firefox: true, answer: declines("appNotOpen") });
  assert.equal(await receiveHeaders(api, { headers: { "content-type": "text/html" } }), undefined);
  assert.equal(await receiveHeaders(api, { statusCode: 404 }), undefined);
  assert.equal(await receiveHeaders(api, { method: "POST" }), undefined);
  assert.deepEqual(notes(api), ["onlyBrowser"]);
  assert.equal(await receiveHeaders(api), undefined);
  assert.deepEqual(notes(api), ["onlyBrowser", "savedByBrowser"]);
});

test("Firefox: a tab opened only for the download is closed", async () => {
  const api = start({ firefox: true, answer: accepts });
  Object.assign(api.tab, { url: "about:blank", openerTabId: 2 });
  await receiveHeaders(api);
  assert.deepEqual(api.calls.removedTabs, [1]);
});

test("Firefox: a test download opens in a tab of its own, which is closed again", async () => {
  const api = start({ firefox: true, answer: accepts });
  await settle();
  const url = "http://127.0.0.1:4000/x/test-download.bin";
  api.port.onMessage.fire({ type: "testDownload", url });
  await settle();
  assert.deepEqual(api.calls.openedTabs, [url]);
  api.tab.url = "about:blank";
  assert.deepEqual(await receiveHeaders(api, { url, originUrl: undefined, headers: { "content-type": "application/octet-stream", "content-length": "60" } }), { cancel: true });
  assert.deepEqual(api.calls.removedTabs, [1]);
});

test("Firefox: a download left to the browser stays there after redirects", async () => {
  const api = start({ firefox: true, answer: accepts });
  await settle();
  const [first, second, last] = ["https://git.example/a.zip", "https://git.example/b.zip", "https://cdn.example/get?id=3"];
  api.port.onMessage.fire({ type: "returnToBrowser", url: first });
  await settle();
  assert.equal(await receiveHeaders(api, { url: first, statusCode: 302, headers: { Location: "/b.zip" } }), undefined);
  assert.equal(await receiveHeaders(api, { url: second, statusCode: 307, headers: { location: last } }), undefined);
  assert.equal(await receiveHeaders(api, { url: last }), undefined);
  assert.deepEqual(sent(api, "download"), []);
  assert.deepEqual(await receiveHeaders(api, { url: last }), { cancel: true }, "but only once");
});

test("two clicks on a link offer the file once, and both copies follow the answer", async () => {
  const api = start({ answer: async (message) => { await settle(20); return accepts(message); } });
  await Promise.all([determine(api, { id: 5 }), determine(api, { id: 6 })]);
  assert.equal(sent(api, "download").length, 1);
  assert.deepEqual(api.calls.cancelled.toSorted(), [5, 6]);
  await determine(api, { id: 7 });
  assert.equal(sent(api, "download").length, 2, "a later click is a new question");
});

test("the app does not learn the page of a download from a private window", async () => {
  const chrome = start({ answer: accepts });
  chrome.tab.incognito = true;
  await determine(chrome, { incognito: true });
  await determine(chrome, { incognito: true, url: "https://cdn.example/a.zip" });
  chrome.contextMenus.onClicked.fire({ menuItemId: "download", linkUrl: "https://files.example.org/b.zip" }, chrome.tab);
  await settle();
  const firefox = start({ firefox: true, answer: accepts });
  await receiveHeaders(firefox, { incognito: true, tabId: -1 });
  const site = "https://files.example.org/";
  assert.deepEqual([...sent(chrome, "download"), ...sent(firefox, "download")].map(({ page, referrer }) => [page, referrer]),
    [[undefined, site], [undefined, undefined], [undefined, site], [undefined, site]]);
  assert.ok(!JSON.stringify([chrome.calls.sent, firefox.calls.sent]).includes("/list"));
});

test("a private download still follows the sites that are left out", async () => {
  const api = start({ answer: accepts });
  Object.assign(api.tab, { incognito: true, url: "https://bank.example.com/" });
  await determine(api, { incognito: true, url: "https://cdn.example/a.zip", referrer: "https://bank.example.com/" });
  assert.deepEqual(sent(api, "download"), []);
});

for (const firefox of [false, true]) {
  test(`${firefox ? "Firefox" : "Chrome"}: a private file that goes back to the browser stays private`, async () => {
    const answers = [{ type: "declined", reason: "onlyBrowserCanFetch" }, { type: "accepted" }, { type: "accepted" }];
    const api = start({ firefox, answer: () => answers.shift() });
    Object.assign(api.tab, { incognito: true, windowId: 9, cookieStoreId: "firefox-private" });
    await settle();
    const [declined, clicked, taken] = ["b", "c", "d"].map((name) => `https://files.example.org/${name}.zip`);
    api.contextMenus.onClicked.fire({ menuItemId: "download", linkUrl: declined }, api.tab);
    await settle();
    api.contextMenus.onClicked.fire({ menuItemId: "download", linkUrl: clicked }, api.tab);
    await settle();
    if (firefox) await receiveHeaders(api, { url: taken, incognito: true });
    else await determine(api, { url: taken, incognito: true });
    for (const url of [clicked, taken]) api.port.onMessage.fire({ type: "returnToBrowser", url });
    await settle();
    const urls = [declined, clicked, taken];
    assert.deepEqual(api.calls.downloads, firefox ? urls.map((url) => ({ url, incognito: true, cookieStoreId: "firefox-private" })) : []);
    assert.deepEqual(api.calls.openedTabs, firefox ? [] : urls.map((url) => ({ url, windowId: 9 })));
  });
}
