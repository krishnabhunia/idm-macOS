// Taking downloads over from the browser. The browser's own copy is only dropped after the app has said "accepted".

import { cookieHeader, storeOfTab } from "./cookies.js";
import { showNote } from "./page.js";
import { isDownload, isWebAddress, nameInDisposition, ownSite, plainType, referrerFor, whoFetches } from "./rules.js";

/** Chrome waits 15 seconds at most. Opening the app and its answer together take up to 13. */
const HOLD_MS = 13_500;

const NOTES = { appNotOpen: "savedByBrowser", onlyBrowserCanFetch: "onlyBrowser" };

const origin = (url) => { try { return new URL(url).origin; } catch { return null; } };

/** Undefined when `promise` takes longer. */
function within(ms, promise) {
  let timer;
  const late = new Promise((resolve) => { timer = setTimeout(resolve, ms); });
  return Promise.race([promise, late]).finally(() => clearTimeout(timer));
}

export class Capture {
  /** Offers still without an answer, by cookie store and address. */
  #offers = new Map();
  /** Private tabs that files were offered from, by address, in case the app gives one back. Never saved. */
  #privateTabs = new Map();

  constructor(api, state, app, { holdMs = HOLD_MS } = {}) {
    Object.assign(this, { api, state, app, holdMs });
  }

  // MARK: Both kinds of browser

  /** Offers a file to the app and resolves with its answer. */
  async handOver(file, storeId) {
    const { method, isPrivate, ...download } = file;
    if (isPrivate) Object.assign(download, { page: undefined, referrer: ownSite(file.referrer, file.url) });
    return this.app.request({
      type: "download", askedByUser: false, ...download,
      userAgent: navigator.userAgent, cookies: await cookieHeader(this.api, file.url, storeId),
    });
  }

  /** Resolves with true when the app took the file. Otherwise the page says why, when there is something to say. */
  async offer(file, tab, storeId) {
    const isTest = this.state.take("tests", file.url);
    if (!isTest) {
      if (this.state.take("browserOnly", file.url, file.finalURL)) return false;
      const who = whoFetches(file, this.state.rules);
      if (who === "onlyBrowser") showNote(this.api, tab, "onlyBrowser");
      if (who !== "app") return false;
    }
    if (file.isPrivate && tab) this.#privateTabs.set(file.url, tab);
    // A second click on the same link shares the answer to the first.
    const key = `${storeId} ${file.url}`;
    if (!this.#offers.has(key)) this.#offers.set(key, this.handOver(file, storeId).finally(() => this.#offers.delete(key)));
    const answer = await this.#offers.get(key);
    if (answer.type === "accepted") return true;
    if (NOTES[answer.reason]) showNote(this.api, tab, NOTES[answer.reason]);
    return false;
  }

  /** Lets the browser download an address without taking it over. What comes from a private window stays private. */
  async leaveToBrowser(url, tab = this.#privateTabs.get(url)) {
    this.#privateTabs.delete(url);
    await this.state.mark("browserOnly", new URL(url).href);
    if (!tab?.incognito) await this.api.downloads.download({ url });
    // Chrome cannot start a private download, but opening the file in the private window does the same.
    else if (this.api.downloads.onDeterminingFilename) await this.api.tabs.create({ url, windowId: tab.windowId });
    else await this.api.downloads.download({ url, incognito: true, cookieStoreId: tab.cookieStoreId });
  }

  /** "Download with Mac Internet Files Download Manager" in the right-click menu. */
  async downloadLink(url, tab) {
    const file = { url, page: tab?.url, referrer: referrerFor(tab?.url, url), askedByUser: true, isPrivate: tab?.incognito };
    const answer = await within(this.holdMs, this.handOver(file, await storeOfTab(this.api, tab)));
    if (answer?.type === "accepted") {
      if (file.isPrivate) this.#privateTabs.set(url, tab);
      return;
    }
    await this.leaveToBrowser(url, tab);
    if (NOTES[answer?.reason]) showNote(this.api, tab, NOTES[answer.reason]);
  }

  // MARK: Chrome, Edge and Brave

  /** chrome.downloads.onDeterminingFilename. The browser waits until `suggest` is called. */
  onDeterminingFilename(item, suggest) {
    let isWaiting = true;
    const goOn = () => {
      if (isWaiting) suggest();
      isWaiting = false;
    };
    const timer = setTimeout(goOn, this.holdMs);
    this.takeOver(item, () => isWaiting)
      .catch(() => {}) // The browser keeps the file.
      .finally(() => { clearTimeout(timer); goOn(); });
    return true;
  }

  async takeOver(item, isWaiting) {
    await this.state.ready;
    const [active] = await this.api.tabs.query({ active: true, lastFocusedWindow: true });
    const tab = active?.incognito === item.incognito ? active : undefined;
    // After a form the address of the reply is the one to fetch, if the form led on to an ordinary one.
    const finalURL = item.finalUrl || item.url;
    const url = item.url in this.state.posted ? finalURL : item.url;
    // A page can hide where it sends people from. The page in front is then the best guess.
    const isFromTab = tab && isWebAddress(tab.url) && (!item.referrer || origin(tab.url) === origin(item.referrer));
    const file = {
      url,
      finalURL,
      fileName: item.filename?.split(/[/\\]/).pop() || undefined,
      mimeType: plainType(item.mime) || undefined,
      size: item.fileSize > 0 ? item.fileSize : undefined,
      referrer: item.referrer || undefined,
      page: isFromTab ? tab.url : item.referrer || undefined,
      method: finalURL in this.state.posted ? "POST" : "GET",
      isPrivate: item.incognito,
    };
    const storeId = tab ? await storeOfTab(this.api, tab) : item.incognito ? "1" : undefined;
    if (!(await this.offer(file, tab, storeId))) return;
    if (!isWaiting()) {
      // The answer came after the browser had gone on. A copy that is already complete stays.
      const [now] = await this.api.downloads.search({ id: item.id });
      if (now?.state !== "in_progress") return;
    }
    await this.api.downloads.cancel(item.id);
    await this.api.downloads.erase({ id: item.id });
  }

  /** Remembers which pages were asked for with a form: `chrome.downloads` does not say. */
  async onBeforeRequest({ url, method }) {
    await this.state.ready;
    if (method !== "GET") await this.state.mark("posted", url);
    else this.state.take("posted", url);
  }

  // MARK: Firefox

  /** webRequest.onHeadersReceived, blocking: Firefox has no onDeterminingFilename. */
  onHeadersReceived(details) {
    const header = (name) => details.responseHeaders?.find((entry) => entry.name.toLowerCase() === name)?.value;
    const disposition = header("content-disposition");
    const mimeType = header("content-type");
    const location = header("location");
    if (location && details.statusCode >= 300 && details.statusCode < 400) return this.followRedirect(details.url, location).catch(() => undefined);
    if (details.statusCode !== 200 || !isDownload(disposition, mimeType)) return undefined;
    return this.takeOverReply(details, {
      url: details.url,
      fileName: nameInDisposition(disposition),
      mimeType: plainType(mimeType) || undefined,
      size: header("content-encoding") ? undefined : Number(header("content-length")) || undefined,
      referrer: referrerFor(details.originUrl, details.url),
      page: isWebAddress(details.originUrl) ? details.originUrl : undefined,
      method: details.method,
      isPrivate: details.incognito,
    }).catch(() => undefined);
  }

  /** Firefox reports the address after redirects, so a download that was left to the browser has to be marked there. */
  async followRedirect(url, location) {
    await this.state.ready;
    if (this.state.take("browserOnly", url)) await this.state.mark("browserOnly", new URL(location, url).href);
  }

  async takeOverReply(details, file) {
    await this.state.ready;
    const isTest = details.url in this.state.tests;
    const tab = details.tabId >= 0 ? await this.api.tabs.get(details.tabId) : undefined;
    const isAccepted = await within(this.holdMs, this.offer(file, tab, details.cookieStoreId));
    if (!isAccepted) return undefined;
    // A tab that was opened only for this download would stay behind empty.
    if (tab && details.type === "main_frame" && tab.url === "about:blank" && (isTest || tab.openerTabId !== undefined)) {
      this.api.tabs.remove(tab.id);
    }
    return { cancel: true };
  }

  // MARK: Test

  /** Starts an ordinary download, which then goes the same way as every other one. */
  async startTest(url) {
    await this.state.mark("tests", url);
    if (this.api.downloads.onDeterminingFilename) await this.api.downloads.download({ url });
    else await this.api.tabs.create({ url, active: false });
  }
}
