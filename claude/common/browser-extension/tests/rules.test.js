import assert from "node:assert/strict";
import { test } from "node:test";
import { extensionOf, isDownload, isExcluded, mediaKind, nameInDisposition, referrerFor, whoFetches } from "../src/rules.js";
import { browserName } from "../src/app.js";
import { RULES } from "./fake-browser.js";

const file = (more) => ({ url: "https://example.org/a.zip", size: 5_000_000, ...more });

test("the rules decide who fetches a file", () => {
  assert.equal(whoFetches(file(), RULES), "app");
  assert.equal(whoFetches(file(), null), "browser", "nothing is taken before the app has sent its rules");
  assert.equal(whoFetches(file(), { ...RULES, captures: false }), "browser");
  assert.equal(whoFetches(file({ url: "https://example.org/a.txt" }), RULES), "browser");
  assert.equal(whoFetches(file({ size: 999_999 }), RULES), "browser");
  assert.equal(whoFetches(file({ size: undefined }), RULES), "app", "an unknown size is not a small size");
  assert.equal(whoFetches(file({ url: "https://bank.example.com/a.pdf" }), RULES), "browser");
  assert.equal(whoFetches(file({ page: "https://online.bank.example.com/" }), RULES), "browser");
  assert.equal(whoFetches(file({ url: "file:///a.zip" }), RULES), "browser");
});

test("files only the browser can fetch are recognised, but only when the rules want them", () => {
  assert.equal(whoFetches(file({ method: "POST" }), RULES), "onlyBrowser");
  assert.equal(whoFetches(file({ url: "blob:https://example.org/1", fileName: "a.pdf" }), RULES), "onlyBrowser");
  assert.equal(whoFetches(file({ url: "blob:https://example.org/1", fileName: "a.txt" }), RULES), "browser");
  assert.equal(whoFetches(file({ url: "blob:https://bank.example.com/1", fileName: "a.pdf" }), RULES), "browser");
});

test("the type comes from the name, the address or the content type", () => {
  assert.equal(whoFetches(file({ url: "https://example.org/get?id=1", fileName: "Report.PDF" }), RULES), "app");
  assert.equal(whoFetches(file({ url: "https://example.org/get?id=1", mimeType: "application/pdf" }), RULES), "app");
  assert.equal(whoFetches(file({ finalURL: "https://cdn.example.net/8812", url: "https://example.org/a.zip" }), RULES), "app");
  assert.equal(extensionOf("a.tar.GZ"), "gz");
  assert.equal(extensionOf(".zip"), "");
  assert.equal(extensionOf(undefined), "");
});

test("excluded sites cover everything below them and nothing beside them", () => {
  assert.ok(isExcluded(["*.intranet.example"], ["https://a.b.intranet.example/x"]));
  assert.ok(isExcluded([" Bank.example.com "], ["https://bank.example.com/x"]));
  assert.ok(!isExcluded(["bank.example.com"], ["https://notbank.example.com", "https://bank.example.com.evil.example", undefined]));
  assert.ok(!isExcluded(["", "*."], ["https://example.org"]));
});

test("names in Content-Disposition", () => {
  assert.equal(nameInDisposition('attachment; filename="a b.zip"'), "a b.zip");
  assert.equal(nameInDisposition("attachment; filename=a.zip; size=1"), "a.zip");
  assert.equal(nameInDisposition("attachment; filename=\"x.zip\"; filename*=UTF-8''na%C3%AFve.zip"), "naïve.zip");
  assert.equal(nameInDisposition("attachment; filename*=UTF-8''%E0%A4%A; filename=y.zip"), "y.zip");
  assert.equal(nameInDisposition("attachment"), undefined);
});

test("Firefox saves attachments and types it cannot show", () => {
  assert.ok(isDownload("attachment", "text/html"));
  assert.ok(isDownload(undefined, "application/octet-stream"));
  for (const type of ["text/html; charset=utf-8", "image/png", "application/pdf", "application/json", "application/xhtml+xml", "video/mp4", undefined]) {
    assert.ok(!isDownload(undefined, type), type);
  }
});

test("media: playlists and files, but not the pieces of a stream", () => {
  assert.equal(mediaKind("https://e.org/v/master.m3u8?t=1", "text/plain", "xmlhttprequest"), "stream");
  assert.equal(mediaKind("https://e.org/v", "application/vnd.apple.mpegurl", "xmlhttprequest"), "stream");
  assert.equal(mediaKind("https://e.org/v.mpd", undefined, "other"), "stream");
  assert.equal(mediaKind("https://e.org/v.mp4", "video/mp4", "media"), "file");
  assert.equal(mediaKind("https://e.org/seg1.m4s", "video/mp4", "xmlhttprequest"), null);
  assert.equal(mediaKind("https://e.org/1.ts", "video/mp2t", "media"), null);
  // Browsers that play streams themselves ask for the pieces as media.
  assert.equal(mediaKind("https://e.org/seg1.m4s?x=1", "video/mp4", "media"), null);
  assert.equal(mediaKind("https://e.org/1", "video/iso.segment", "media"), null);
  assert.equal(mediaKind("https://e.org/data", "application/json", "xmlhttprequest"), null);
});

test("other sites do not learn the whole address of the page", () => {
  assert.equal(referrerFor("https://a.example/x?y#z", "https://a.example/f"), "https://a.example/x?y");
  assert.equal(referrerFor("https://a.example/x?y", "https://b.example/f"), "https://a.example/");
  assert.equal(referrerFor("https://a.example", "https://a.example/f"), "https://a.example/");
  assert.equal(referrerFor("https://a.example/x", "http://b.example/f"), undefined);
  assert.equal(referrerFor("about:blank", "https://b.example/f"), undefined);
});

test("each browser is told apart", () => {
  const brands = (...names) => ({ userAgent: "Chrome/140", userAgentData: { brands: names.map((brand) => ({ brand })) } });
  assert.equal(browserName(brands("Chromium", "Google Chrome")), "Chrome");
  assert.equal(browserName(brands("Chromium", "Microsoft Edge")), "Edge");
  assert.equal(browserName(brands("Chromium", "Brave")), "Brave");
  assert.equal(browserName({ userAgent: "Mozilla/5.0 (Macintosh) Gecko/20100101 Firefox/146.0" }), "Firefox");
});
