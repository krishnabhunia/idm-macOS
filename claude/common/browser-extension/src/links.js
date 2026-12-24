// The right-click menu and lists of links.

import { cookieHeader, storeOfTab } from "./cookies.js";
import { askPage, showNote } from "./page.js";
import { ownSite } from "./rules.js";

const WEB = ["http://*/*", "https://*/*"];

const ITEMS = [
  { id: "download", title: "Download with Mac Internet Files Download Manager", contexts: ["link", "image", "video", "audio"], targetUrlPatterns: WEB },
  { id: "selection", title: "Download selected links", contexts: ["selection"] },
  { id: "page", title: "Download all links on this page…", contexts: ["page", "frame", "link"] },
];

export class Links {
  constructor(api, app, capture) {
    Object.assign(this, { api, app, capture });
  }

  async addMenu() {
    await this.api.contextMenus.removeAll();
    for (const item of ITEMS) this.api.contextMenus.create(item);
  }

  async onClicked(info, tab) {
    if (info.menuItemId === "download") await this.capture.downloadLink(info.linkUrl ?? info.srcUrl, tab);
    else await this.collect(tab, info.frameId ?? 0, info.menuItemId === "selection");
  }

  /** Asks the page for its links and shows them in the app. */
  async collect(tab, frameId, selected) {
    const links = await askPage(this.api, tab.id, frameId, { type: "collectLinks", selected });
    if (links?.length) await this.send(tab, links, selected);
  }

  async send(tab, links, selected) {
    // The app uses the cookies for every link of the list, so they are only sent when all links are on one site.
    const hosts = new Set(links.map(({ url }) => new URL(url).host));
    const cookies = hosts.size === 1 ? await cookieHeader(this.api, links[0].url, await storeOfTab(this.api, tab)) : undefined;
    const page = !tab.incognito ? tab.url : hosts.size === 1 ? ownSite(tab.url, links[0].url) : undefined;
    const answer = await this.app.request({ type: "links", links, selected, page, userAgent: navigator.userAgent, cookies });
    if (answer.reason === "appNotOpen") showNote(this.api, tab, "notOpen");
  }
}
