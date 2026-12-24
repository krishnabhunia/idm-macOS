// Video and audio that pages play. The app looks at each one and answers with the qualities it can fetch.

import { cookieHeader, storeOfTab } from "./cookies.js";
import { askPage, showNote } from "./page.js";
import { isExcluded, mediaAddress, mediaKind, ownSite, referrerFor } from "./rules.js";

const APP_NAME = "Mac Internet Files Download Manager";

export class Media {
  #queues = new Map();

  constructor(api, state, app) {
    Object.assign(this, { api, state, app });
  }

  /** webRequest.onHeadersReceived, only watching. */
  async onHeadersReceived(details) {
    if (details.tabId < 0 || ![200, 206].includes(details.statusCode)) return;
    const header = (name) => details.responseHeaders?.find((entry) => entry.name.toLowerCase() === name)?.value;
    const mimeType = header("content-type");
    const kind = mediaKind(details.url, mimeType, details.type);
    if (!kind) return;
    await this.state.ready;
    const { rules } = this.state;
    const page = details.documentUrl ?? details.initiator ?? details.originUrl;
    if (!rules || isExcluded(rules.excludedSites, [details.url, page])) return;
    // The smallest size keeps out clicks and other sounds of the page.
    const size = Number(header("content-range")?.split("/")[1] ?? header("content-length"));
    if (kind === "file" && size > 0 && size < rules.smallestBytes) return;
    const url = mediaAddress(details.url);
    await this.inOrder(details.tabId, () => this.add(details.tabId, { url, frameId: details.frameId, mimeType, referrer: referrerFor(page, url), media: null }));
  }

  /** One after another for each tab: a stream's main playlist names the others, which must not be reported again. */
  inOrder(tabId, work) {
    const next = (this.#queues.get(tabId) ?? Promise.resolve()).then(work).catch(() => {});
    this.#queues.set(tabId, next);
    return next;
  }

  async add(tabId, entry) {
    const tab = this.state.tab(tabId);
    if (tab.known.includes(entry.url)) return;
    tab.known.push(entry.url);
    tab.entries.push(entry);
    await this.report(tabId, entry);
  }

  /** Fills in `entry.media`. Without the app it stays null and is tried again when the app opens. */
  async report(tabId, entry) {
    const tab = await this.api.tabs.get(tabId);
    const wasOpen = this.app.isOpen;
    const answer = await this.app.request({
      type: "media", url: entry.url, title: tab.title || new URL(entry.url).hostname, mimeType: entry.mimeType,
      page: tab.incognito ? undefined : tab.url, referrer: tab.incognito ? ownSite(entry.referrer, entry.url) : entry.referrer,
      userAgent: navigator.userAgent, cookies: await cookieHeader(this.api, entry.url, await storeOfTab(this.api, tab)),
    });
    const list = this.state.tab(tabId);
    if (!list.entries.includes(entry)) return; // The tab shows another page by now.
    if (answer.type === "mediaFound") {
      entry.media = answer.media;
      const { variants, parts = [] } = answer.media;
      // The other playlists of the stream: its qualities, languages and subtitles.
      list.known.push(...variants.flatMap(({ source }) => [source?.hls?.video, source?.hls?.audio]).filter(Boolean), ...parts);
    } else if (answer.reason !== "appNotOpen" || (wasOpen && !this.app.isOpen)) {
      // An app that went away while it looked at this one may have crashed on it, so it is not sent again.
      list.entries.splice(list.entries.indexOf(entry), 1);
    }
    await this.state.save();
    await this.show(tabId, entry.frameId);
  }

  /** The app has just opened: ask about what was found before. */
  async reportWaiting() {
    for (const [tabId, { entries }] of Object.entries(this.state.tabs)) {
      for (const entry of entries.filter((entry) => !entry.media)) {
        // An answer may still come before its turn.
        this.inOrder(Number(tabId), () => (entry.media ? undefined : this.report(Number(tabId), entry)));
      }
    }
  }

  /** Every page again, after the rules changed. */
  async showAll() {
    for (const [tabId, { entries }] of Object.entries(this.state.tabs)) {
      for (const frameId of new Set(entries.map((entry) => entry.frameId))) await this.show(Number(tabId), frameId);
    }
  }

  async show(tabId, frameId) {
    const found = this.found(tabId);
    const count = found.filter(({ media }) => !media.problem).length;
    await Promise.all([
      this.api.action.setBadgeText({ tabId, text: count ? String(count) : "" }),
      this.api.action.setTitle({ tabId, title: count ? `${APP_NAME}, ${count} media found` : APP_NAME }),
    ]).catch(() => {}); // The tab may be gone.
    const media = this.state.rules?.showsVideoButton
      ? found.filter((entry) => entry.frameId === frameId).map(({ url, media }) => ({ url, ...media })) : [];
    await askPage(this.api, tabId, frameId, { type: "media", media });
  }

  found(tabId) {
    return (this.state.tabs[tabId]?.entries ?? []).filter((entry) => entry.media);
  }

  /** The user chose a quality. */
  async download(tab, mediaID, variantID) {
    const choose = (media, id) => this.app.request({ type: "downloadMedia", mediaID: media, variantID: id });
    let answer = await choose(mediaID, variantID);
    const entry = this.found(tab.id).find(({ media }) => media.id === mediaID);
    if (answer.reason === "invalidMessage" && entry) {
      // The app was restarted or its list cleared: it has to look at the media again.
      const label = entry.media.variants.find(({ id }) => id === variantID)?.label;
      await this.report(tab.id, entry);
      const variant = entry.media.variants.find((variant) => variant.label === label);
      if (variant) answer = await choose(entry.media.id, variant.id);
    }
    if (answer.reason === "appNotOpen") showNote(this.api, tab, "notOpen");
  }

  /** The tab shows another page. */
  async forget(tabId) {
    if (!(tabId in this.state.tabs)) return;
    delete this.state.tabs[tabId];
    this.#queues.delete(tabId);
    await this.state.save();
  }
}
