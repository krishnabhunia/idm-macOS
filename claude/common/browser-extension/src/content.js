// Runs in every page and frame: the panel on videos, the button for selected links, notes, and lists of links.

(() => {
  const api = globalThis.browser ?? globalThis.chrome;
  // A copy left behind by an update of the extension has lost its connection and does not count.
  if (globalThis.isDownloadScriptAlive?.()) return;
  globalThis.isDownloadScriptAlive = () => Boolean(api.runtime?.id);

  const { element, icon, qualities, css } = globalThis.downloadUI;
  /** Rejected after an update of the extension, until the page is loaded again. */
  const send = async (message) => { try { return await api.runtime.sendMessage(message); } catch { return undefined; } };

  const STYLE = css + `
    * { box-sizing: border-box; }
    .root { --line: #d5dcda; --muted: #525c59; --accent: #0b6b5d; --focus: #6ed3c0; position: absolute; color: #1c2321;
      font: 13px/1.35 -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif; }
    .panel { width: 296px; border-radius: 11px; background: #fff; box-shadow: 0 10px 28px rgba(0,0,0,.35); overflow: clip; }
    .title { display: flex; align-items: center; gap: 8px; padding: 8px 8px 8px 12px; background: var(--accent); color: #fff; font-weight: 600; }
    .title span { flex: 1; }
    .title button { border: 0; background: transparent; padding: 4px; }
    .small, .selected { display: flex; align-items: center; border: 0; background: var(--accent); color: #fff; }
    .small { gap: 6px; height: 34px; padding: 0 11px; border-radius: 9px; outline: 1px solid #a9e0d5; }
    .selected { gap: 7px; height: 32px; padding: 0 12px; border-radius: 8px; font-weight: 600; white-space: nowrap; box-shadow: 0 6px 16px rgba(16,40,35,.3); }
    .note { display: flex; gap: 9px; align-items: flex-start; width: max-content; max-width: 274px; background: #fff; border-radius: 10px;
      padding: 10px 12px; line-height: 1.4; box-shadow: 0 10px 28px rgba(0,0,0,.35); }
    .note svg { color: #a05a00; }
  `;

  /** An element of ours on top of the page. Pages can neither style it nor look into it. */
  function overlay(...children) {
    const host = document.createElement("div");
    host.style.cssText = "all: initial !important; position: absolute !important; top: 0 !important; left: 0 !important; z-index: 2147483647 !important;";
    const root = element("div", { className: "root" }, ...children);
    host.attachShadow({ mode: "closed" }).append(element("style", { textContent: STYLE }), root);
    document.documentElement.append(host);
    return {
      host, root,
      /** Puts a corner at a place in the window; it then scrolls with the page. */
      place(x, y, corner = "left") {
        const zero = host.getBoundingClientRect();
        root.style.left = `${x - zero.left - (corner === "right" ? root.offsetWidth : 0)}px`;
        root.style.top = `${y - zero.top}px`;
      },
    };
  }

  // MARK: Notes

  const NOTES = {
    savedByBrowser: ["warning", "Mac Internet Files Download Manager isn’t open. The browser is saving this file itself."],
    onlyBrowser: ["warning", "Only the browser can download this file, so the browser is saving it."],
    notOpen: ["warning", "Mac Internet Files Download Manager isn’t open."],
    protected: ["key", "This video is protected by its provider and can’t be downloaded."],
  };
  const NOTE_MS = 8000;

  function noteBox(name) {
    const [symbol, text] = NOTES[name];
    return element("div", { className: "note", role: "status" }, icon(symbol, 18), element("span", {}, text));
  }

  let shownNote;
  function showNote(name) {
    shownNote?.host.remove();
    const box = (shownNote = overlay(noteBox(name)));
    box.root.style.position = "fixed";
    Object.assign(box.root.style, { top: "14px", right: "14px" });
    setTimeout(() => box.host.remove(), NOTE_MS);
  }

  // MARK: The panel on videos

  /** Media id to { box, video }. */
  const panels = new Map();
  const closed = new Set();
  let shrunk = false;

  const area = (video) => { const { width, height } = video.getBoundingClientRect(); return width * height; };

  /** The video that plays this address, else the largest one still without a panel. */
  function videoFor(media) {
    const taken = new Set([...panels.values()].map(({ video }) => video));
    const free = [...document.querySelectorAll("video")].filter((video) => !taken.has(video) && area(video) >= 120 * 90);
    return free.find((video) => video.currentSrc === media.url) ?? free.sort((a, b) => area(b) - area(a))[0];
  }

  function fill(root, media) {
    if (shrunk) {
      const open = element("button", { className: "small", type: "button", ariaLabel: "Download this video" }, icon("tray", 18), icon("down", 14));
      open.addEventListener("click", () => { shrunk = false; refill(); });
      root.replaceChildren(open);
      return;
    }
    const shrink = element("button", { type: "button", ariaLabel: "Shrink to small button" }, icon("down", 15));
    shrink.addEventListener("click", () => { shrunk = true; refill(); });
    const close = element("button", { type: "button", ariaLabel: "Close" }, icon("close", 15));
    close.addEventListener("click", () => { closed.add(media.id); removePanel(media.id); });
    root.replaceChildren(element("div", { className: "panel" },
      element("div", { className: "title" }, icon("media", 18), element("span", {}, "Download this video"), shrink, close),
      qualities(media, (variant) => send({ type: "downloadMedia", mediaID: media.id, variantID: variant.id }))));
  }

  function refill() {
    for (const { box, media } of panels.values()) fill(box.root, media);
    placePanels();
  }

  function removePanel(id) {
    panels.get(id)?.box.host.remove();
    panels.delete(id);
  }

  let allMedia = [];
  function showMedia(media) {
    allMedia = media;
    for (const id of panels.keys()) if (!media.some((other) => other.id === id)) removePanel(id);
    addPanels();
    timer ??= setInterval(addPanels, 1000); // Players appear, move and change size without telling anyone.
  }
  let timer;

  function addPanels() {
    if (allMedia.length === 0) { clearInterval(timer); timer = undefined; }
    for (const media of allMedia) {
      const isProtected = media.problem === "protected";
      if (panels.has(media.id) || closed.has(media.id) || media.isAudio || (media.variants.length === 0 && !isProtected)) continue;
      const video = videoFor(media);
      if (!video) continue;
      const box = overlay();
      panels.set(media.id, { box, video, media });
      if (isProtected) {
        box.root.append(noteBox("protected"));
        setTimeout(() => { closed.add(media.id); removePanel(media.id); }, NOTE_MS);
      } else {
        fill(box.root, media);
      }
    }
    placePanels();
  }

  function placePanels() {
    for (const [id, { box, video }] of panels) {
      if (!video.isConnected) { removePanel(id); continue; }
      const { top, right, width } = video.getBoundingClientRect();
      box.root.style.display = width === 0 ? "none" : "";
      box.place(right - 16, top + 16, "right");
    }
  }
  addEventListener("resize", placePanels);
  addEventListener("scroll", placePanels, { capture: true, passive: true });

  // MARK: Links

  const isWeb = (url) => /^https?:/i.test(url);

  function collectLinks(selected) {
    const selection = getSelection();
    const found = new Map();
    for (const link of document.links) {
      const url = typeof link.href === "string" ? link.href.replace(/#.*/, "") : "";
      if (isWeb(url) && !found.has(url) && (!selected || selection.containsNode(link, true))) {
        found.set(url, { url, text: link.textContent.trim().replace(/\s+/g, " ").slice(0, 200) });
      }
    }
    return [...found.values()];
  }

  let selectedButton;
  async function offerSelectedLinks() {
    selectedButton?.host.remove();
    selectedButton = undefined;
    const selection = getSelection();
    if (!selection || selection.isCollapsed) return;
    const links = collectLinks(true);
    if (links.length < 2) return;
    // Text with a few ordinary links is selected all the time: at least one link must be a file the app takes.
    const types = (await send({ type: "fileTypes" })) ?? [];
    if (!links.some(({ url }) => types.includes(/\.([a-z0-9]+)$/i.exec(new URL(url).pathname)?.[1].toLowerCase()))) return;
    const button = element("button", { className: "selected", type: "button" }, icon("tray", 16), `Download ${links.length} selected links`);
    // Pressing the button must not clear the selection before the click arrives.
    button.addEventListener("mousedown", (event) => event.preventDefault());
    button.addEventListener("click", () => { selectedButton?.host.remove(); send({ type: "selectedLinks", links }); });
    selectedButton?.host.remove();
    selectedButton = overlay(button);
    const { right, top, height } = selection.getRangeAt(0).getBoundingClientRect();
    selectedButton.place(Math.min(right + 12, innerWidth - selectedButton.root.offsetWidth - 12), Math.min(Math.max(top + height / 2, 12), innerHeight - 44));
  }
  let selectionTimer;
  document.addEventListener("selectionchange", () => {
    clearTimeout(selectionTimer);
    selectionTimer = setTimeout(offerSelectedLinks, 300);
  });

  // MARK: Messages from the background script

  api.runtime.onMessage.addListener((message, _sender, answer) => {
    if (message.type === "note") showNote(message.note);
    else if (message.type === "media") showMedia(message.media);
    else if (message.type === "collectLinks") answer(collectLinks(message.selected));
  });
  // A script put into a page that was open already must not make the background script forget what it found there.
  if (document.readyState === "loading") send({ type: "pageStarted" });
})();
