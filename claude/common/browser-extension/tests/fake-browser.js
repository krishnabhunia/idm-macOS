// Just enough of the browser's extension API, with an app at the other end of the native connection.

function event() {
  const listeners = [];
  return {
    addListener: (listener, ...rest) => { listeners.push({ listener, rest }); },
    /** Calls every listener and returns the first answer that is not undefined. */
    fire: (...values) => listeners.map(({ listener }) => listener(...values)).find((answer) => answer !== undefined),
    listeners,
  };
}

function storageArea(values) {
  return {
    get: async (key) => (key in values ? { [key]: structuredClone(values[key]) } : {}),
    set: async (entries) => { Object.assign(values, structuredClone(entries)); },
  };
}

export const RULES = { captures: true, fileTypes: ["zip", "pdf", "mp4"], smallestBytes: 1_000_000, excludedSites: ["bank.example.com"], showsVideoButton: true };

/**
 * `answer(message)` plays the app and returns its answer, or undefined to stay silent.
 * `saved` holds what storage contains; pass the same object again to play a restarted service worker.
 */
export function fakeBrowser({ firefox = false, answer = () => undefined, saved = { local: {}, session: {} }, rules = RULES, isInstalled = true } = {}) {
  const calls = { sent: [], toPages: [], downloads: [], cancelled: [], erased: [], removedTabs: [], openedTabs: [], cookieRequests: [], menu: [], badges: {} };
  const tab = { id: 1, url: "https://files.example.org/list", title: "Files", active: true, incognito: false };
  let port;

  const api = {
    calls, tab,
    get port() { return port; },
    runtime: {
      id: "test", lastError: null,
      getManifest: () => ({ version: "1.0.0" }),
      connectNative() {
        const opened = (port = { onMessage: event(), onDisconnect: event(), postMessage });
        async function postMessage(message) {
          calls.sent.push(message);
          const reply = message.type === "hello" ? { type: "settings", id: message.id, ...rules } : await answer(message);
          if (reply) queueMicrotask(() => opened.onMessage.fire({ id: message.id, ...reply }));
        }
        if (!isInstalled) queueMicrotask(() => opened.onDisconnect.fire(opened));
        return opened;
      },
      onMessage: event(), onInstalled: event(), onStartup: event(),
    },
    storage: { local: storageArea(saved.local), session: storageArea(saved.session) },
    permissions: { contains: async () => true, onAdded: event(), onRemoved: event() },
    alarms: { get: async () => undefined, create() {}, onAlarm: event() },
    action: {
      setBadgeText: async ({ tabId, text }) => { calls.badges[tabId] = text; },
      setTitle: async () => {}, setBadgeBackgroundColor() {}, setBadgeTextColor() {},
    },
    contextMenus: { removeAll: async () => { calls.menu = []; }, create: (item) => { calls.menu.push(item); }, onClicked: event() },
    cookies: {
      getAll: async (query) => {
        calls.cookieRequests.push(query);
        return [{ name: "a", value: "1", path: "/" }, { name: "b", value: "2", path: "/deep" }];
      },
      getAllCookieStores: async () => [{ id: "0", tabIds: [1] }],
    },
    downloads: {
      download: async ({ url, ...how }) => { calls.downloads.push(Object.keys(how).length ? { url, ...how } : url); return 7; },
      cancel: async (id) => { calls.cancelled.push(id); },
      erase: async ({ id }) => { calls.erased.push(id); },
      search: async () => [{ state: api.downloadState ?? "in_progress" }],
      ...(!firefox && { onDeterminingFilename: event() }),
    },
    tabs: {
      query: async () => [tab], get: async () => tab,
      remove: async (id) => { calls.removedTabs.push(id); },
      create: async ({ url, windowId }) => { calls.openedTabs.push(windowId ? { url, windowId } : url); },
      sendMessage: async (tabId, message, { frameId }) => {
        calls.toPages.push({ tabId, frameId, ...message });
        return api.pageAnswer?.(message);
      },
      onRemoved: event(),
    },
    scripting: { executeScript: async () => {} },
    webRequest: { onBeforeRequest: event(), onHeadersReceived: event() },
  };
  return api;
}

export const settle = (ms = 5) => new Promise((resolve) => { setTimeout(resolve, ms); });

/** Offers a download the way Chrome does. Resolves when the browser may go on, with the time that took. */
export async function determine(api, item = {}) {
  await settle();
  const started = Date.now();
  await new Promise((resolve) => {
    api.downloads.onDeterminingFilename.fire({
      id: 5, url: "https://files.example.org/a.zip", finalUrl: "", filename: "a.zip", mime: "application/zip", fileSize: 5_000_000,
      referrer: "https://files.example.org/list", incognito: false, ...item,
    }, resolve);
  });
  return Date.now() - started;
}

/** The answer of Firefox's blocking listener. */
export async function receiveHeaders(api, { headers = {}, ...details } = {}) {
  await settle();
  const all = { "content-type": "application/zip", "content-length": "5000000", ...headers };
  return api.webRequest.onHeadersReceived.fire({
    url: "https://files.example.org/get?id=3", method: "GET", statusCode: 200, type: "main_frame", tabId: 1, frameId: 0,
    originUrl: "https://files.example.org/list", responseHeaders: Object.entries(all).map(([name, value]) => ({ name, value })), ...details,
  });
}
