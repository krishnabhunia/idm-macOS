// The connection to the app, through the helper program the browser starts. See BridgeMessages.swift for the messages.

const HOST = "io.github.krishnabhunia.mac_internet_files_download_manager";

/** The name the app knows this browser by. */
export function browserName(navigator) {
  const brands = (navigator.userAgentData?.brands ?? []).map((entry) => entry.brand);
  if (navigator.brave || brands.includes("Brave")) return "Brave";
  if (brands.includes("Microsoft Edge")) return "Edge";
  return /Firefox\//.test(navigator.userAgent) ? "Firefox" : "Chrome";
}

export class App {
  /** True while the app itself answers, not only the helper. */
  isOpen = false;
  #port = null;
  #connecting = null;
  #helloID = null;
  #waiting = new Map();

  /** `onMessage` gets settings, returnToBrowser and testDownload. */
  constructor(api, onMessage) {
    this.api = api;
    this.onMessage = onMessage;
  }

  /** Does nothing when already connected. The first message is always `hello`. */
  connect() {
    if (this.#port) return Promise.resolve();
    return (this.#connecting ??= this.#open().finally(() => { this.#connecting = null; }));
  }

  async #open() {
    const hello = await this.#hello();
    const port = this.api.runtime.connectNative(HOST);
    port.onMessage.addListener((message) => this.#receive(message));
    port.onDisconnect.addListener(() => {
      void this.api.runtime.lastError; // Read, or the browser logs it as an error.
      if (this.#port !== port) return;
      this.#port = null;
      this.isOpen = false;
      for (const answer of this.#waiting.values()) answer({ type: "declined", reason: "appNotOpen" });
      this.#waiting.clear();
    });
    this.#port = port;
    port.postMessage(hello);
  }

  async #hello() {
    this.#helloID = crypto.randomUUID();
    return {
      type: "hello", id: this.#helloID, browser: browserName(navigator),
      extensionVersion: this.api.runtime.getManifest().version,
      allowedOnAllSites: await this.api.permissions.contains({ origins: ["<all_urls>"] }),
    };
  }

  /** Tells the app that the extension's permissions changed. */
  async sayHello() {
    await this.connect();
    this.#port?.postMessage(await this.#hello());
  }

  /** Sends a message and resolves with its answer. Without the helper or the app that is "declined, appNotOpen". */
  async request(message) {
    await this.connect().catch(() => {});
    const id = crypto.randomUUID();
    return new Promise((resolve) => {
      this.#waiting.set(id, resolve);
      // A half character in a page title would make the whole message unreadable for the app.
      const clean = (_, value) => (typeof value === "string" ? value.toWellFormed() : value);
      try {
        this.#port.postMessage(JSON.parse(JSON.stringify({ ...message, id }, clean)));
      } catch {
        this.#waiting.delete(id);
        resolve({ type: "declined", reason: "appNotOpen" });
      }
    });
  }

  #receive(message) {
    if (message.id === this.#helloID) this.isOpen = message.type === "settings";
    const answer = this.#waiting.get(message.id);
    this.#waiting.delete(message.id);
    if (answer) answer(message);
    else this.onMessage(message);
  }
}
