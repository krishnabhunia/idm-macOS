// The toolbar button's popup: what was found on this page.

const api = globalThis.browser ?? globalThis.chrome;
const { element, icon, qualities, css } = globalThis.downloadUI;
const main = document.querySelector("main");
document.head.append(element("style", { textContent: css }));

const PROBLEMS = {
  protected: ["key", "This video is protected by its provider and can’t be downloaded."],
  live: ["warning", "Live, no end"],
  unsupported: ["warning", "Format not supported"],
};

const note = (symbol, text) => element("p", { className: "note" }, icon(symbol, 18), element("span", {}, text));

function button(title, action) {
  const node = element("button", { type: "button" }, title);
  node.addEventListener("click", action);
  return node;
}

async function show() {
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  const state = await api.runtime.sendMessage({ type: "popup", tabId: tab.id });
  const send = async (message) => { await api.runtime.sendMessage({ ...message, tabId: tab.id }); close(); };

  main.replaceChildren(element("h1", {}, icon("tray", 16), "Mac Internet Files Download Manager"));
  if (!state.isOpen) main.append(note("warning", "Mac Internet Files Download Manager isn’t open."));
  for (const media of state.media) {
    main.append(element("section", {}, element("h2", {}, media.title), media.problem
      ? note(...PROBLEMS[media.problem])
      : qualities(media, (variant) => send({ type: "downloadMedia", mediaID: media.id, variantID: variant.id }))));
  }
  if (state.media.length === 0) main.append(element("p", { className: "plain" }, "No video or audio found on this page."));

  const footer = element("footer", {}, button("Download all links on this page…", () => send({ type: "allLinks" })));
  if (!state.isAllowed) {
    footer.append(button("Allow on all sites", async () => { if (await api.permissions.request({ origins: ["<all_urls>"] })) show(); }));
  }
  main.append(footer);
}

show();
