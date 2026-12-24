// Talking to the scripts inside web pages.

/** Asks the page script. Puts it into pages that were open before the extension was installed. Undefined where none may run. */
export async function askPage(api, tabId, frameId, message) {
  const send = () => api.tabs.sendMessage(tabId, message, { frameId });
  try {
    return await send();
  } catch {
    try {
      await api.scripting.executeScript({ target: { tabId, frameIds: [frameId] }, files: ["ui.js", "content.js"] });
      return await send();
    } catch {
      return undefined;
    }
  }
}

/** `note`: "savedByBrowser", "onlyBrowser" or "notOpen". */
export function showNote(api, tab, note) {
  return tab ? askPage(api, tab.id, 0, { type: "note", note }) : undefined;
}
