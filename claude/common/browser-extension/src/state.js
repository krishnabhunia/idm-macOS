// What must survive when the browser stops the background script between two events. `storage.session` stays in memory:
// addresses never reach the disk. Only the app's rules are kept for the next start of the browser.

const KEEP_MS = 60_000;

export class State {
  /** The app's `settings`, or null until the app has answered once. Nothing is captured before that. */
  rules = null;
  /** Addresses last asked for with something other than GET, and when. `chrome.downloads` does not tell the method. */
  posted = {};
  /** Addresses the browser itself must download, and when that was asked. */
  browserOnly = {};
  /** Addresses of test downloads. They are handed over whatever the rules say. */
  tests = {};
  /** Tab id to { known: [url], entries: [{ url, frameId, mimeType, referrer, media }] }. */
  tabs = {};

  constructor(api) {
    this.api = api;
    /** Every event handler waits for this first. */
    this.ready = this.load();
  }

  async load() {
    const [{ state }, { rules }] = await Promise.all([this.api.storage.session.get("state"), this.api.storage.local.get("rules")]);
    Object.assign(this, state);
    this.rules = rules ?? null;
  }

  save() {
    const { posted, browserOnly, tests, tabs } = this;
    return this.api.storage.session.set({ state: { posted, browserOnly, tests, tabs } });
  }

  saveRules(rules) {
    this.rules = rules;
    return this.api.storage.local.set({ rules });
  }

  /** Marks an address in `posted`, `browserOnly` or `tests`, and forgets old marks. */
  mark(list, url) {
    const now = Date.now();
    for (const [other, time] of Object.entries(this[list])) if (now - time > KEEP_MS) delete this[list][other];
    this[list][url] = now;
    return this.save();
  }

  /** True once for each mark. */
  take(list, ...urls) {
    const found = urls.filter((url) => url in this[list]);
    for (const url of found) delete this[list][url];
    if (found.length) this.save();
    return found.length > 0;
  }

  tab(id) {
    return (this.tabs[id] ??= { known: [], entries: [] });
  }
}
