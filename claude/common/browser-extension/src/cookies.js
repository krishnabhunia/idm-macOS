/**
 * The Cookie header for exactly this address, or undefined. Read only when a download is handed over, and never stored.
 * `storeId` keeps private windows and Firefox containers apart.
 */
export async function cookieHeader(api, url, storeId) {
  try {
    const cookies = await api.cookies.getAll({ url, ...(storeId && { storeId }) });
    return cookies.toSorted((a, b) => b.path.length - a.path.length).map(({ name, value }) => `${name}=${value}`).join("; ") || undefined;
  } catch {
    return undefined; // Not allowed on this site: the app tries without.
  }
}

export async function storeOfTab(api, tab) {
  if (!tab) return undefined;
  if (tab.cookieStoreId) return tab.cookieStoreId;
  const stores = await api.cookies.getAllCookieStores();
  return stores.find((store) => store.tabIds.includes(tab.id))?.id;
}
