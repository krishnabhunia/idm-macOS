// Connects the browser's events with the parts that handle them. Listeners are added at once, not after waiting for
// something: otherwise the event that woke this script would be lost.

import { App } from "./app.js";
import { Capture } from "./capture.js";
import { Links } from "./links.js";
import { Media } from "./media.js";
import { State } from "./state.js";

const ALL = ["<all_urls>"];

export function startBackground(api, options) {
  const state = new State(api);
  const app = new App(api, onAppMessage);
  const capture = new Capture(api, state, app, options);
  const media = new Media(api, state, app);
  const links = new Links(api, app, capture);
  const connect = () => app.connect().catch(() => {});

  async function onAppMessage(message) {
    await state.ready;
    if (message.type === "settings") {
      const { type, id, ...rules } = message;
      await state.saveRules(rules);
      await media.showAll();
      await media.reportWaiting();
    } else if (message.type === "returnToBrowser") {
      await capture.leaveToBrowser(message.url);
    } else if (message.type === "testDownload") {
      await capture.startTest(message.url);
    }
  }

  // MARK: Downloads

  if (api.downloads.onDeterminingFilename) {
    api.downloads.onDeterminingFilename.addListener((item, suggest) => capture.onDeterminingFilename(item, suggest));
    api.webRequest.onBeforeRequest.addListener((details) => { capture.onBeforeRequest(details); }, { urls: ALL, types: ["main_frame", "sub_frame"] });
  } else {
    api.webRequest.onHeadersReceived.addListener((details) => capture.onHeadersReceived(details),
      { urls: ALL, types: ["main_frame", "sub_frame", "other"] }, ["blocking", "responseHeaders"]);
  }

  // MARK: Video and audio

  api.webRequest.onHeadersReceived.addListener((details) => { media.onHeadersReceived(details); },
    { urls: ALL, types: ["media", "xmlhttprequest", "object", "other"] }, ["responseHeaders"]);
  api.tabs.onRemoved.addListener(async (tabId) => {
    await state.ready;
    await media.forget(tabId);
  });

  // MARK: Pages and the toolbar button

  const requests = {
    /** A new page is in the tab, so what was found before is gone. */
    pageStarted: (_, sender) => (sender.frameId === 0 ? media.forget(sender.tab.id) : undefined),
    fileTypes: () => state.rules?.fileTypes ?? [],
    selectedLinks: ({ links: list }, sender) => links.send(sender.tab, list, true),
    downloadMedia: async ({ mediaID, variantID, tabId }, sender) =>
      media.download(sender.tab ?? (await api.tabs.get(tabId)), mediaID, variantID),
    popup: async ({ tabId }) => ({
      isOpen: app.isOpen,
      isAllowed: await api.permissions.contains({ origins: ALL }),
      media: media.found(tabId).map((entry) => entry.media),
    }),
    allLinks: async ({ tabId }) => links.collect(await api.tabs.get(tabId), 0, false),
  };
  api.runtime.onMessage.addListener((message, sender, answer) => {
    const handle = requests[message.type];
    if (!handle) return false;
    state.ready.then(() => handle(message, sender)).then(answer, () => answer());
    return true;
  });

  api.contextMenus.onClicked.addListener(async (info, tab) => {
    await state.ready;
    await links.onClicked(info, tab);
  });

  // MARK: Staying connected

  api.runtime.onInstalled.addListener(() => links.addMenu());
  api.runtime.onStartup.addListener(connect);
  for (const change of [api.permissions.onAdded, api.permissions.onRemoved]) change.addListener(() => { app.sayHello().catch(() => {}); });
  // The helper's file may be written after the extension was installed, so the connection is tried again and again.
  api.alarms.onAlarm.addListener(connect);
  api.alarms.get("connect").then((alarm) => alarm ?? api.alarms.create("connect", { periodInMinutes: 0.5 }));
  api.action.setBadgeBackgroundColor({ color: "#0b6b5d" });
  api.action.setBadgeTextColor({ color: "#ffffff" });
  connect();
}
