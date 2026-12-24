// Decisions that need no browser: what is a download, and who should fetch it.

/** For addresses that say nothing about the type, such as /download?id=3. */
const TYPES = {
  "application/gzip": "gz", "application/x-gzip": "gz", "application/zip": "zip", "application/x-zip-compressed": "zip",
  "application/x-7z-compressed": "7z", "application/vnd.rar": "rar", "application/x-rar-compressed": "rar", "application/x-tar": "tar",
  "application/x-bzip2": "bz2", "application/x-apple-diskimage": "dmg", "application/x-iso9660-image": "iso",
  "application/pdf": "pdf", "application/msword": "doc", "application/vnd.ms-excel": "xls", "application/vnd.ms-powerpoint": "ppt",
  "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
  "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
  "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
  "audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/x-m4a": "m4a", "audio/flac": "flac", "audio/wav": "wav", "audio/x-wav": "wav",
  "audio/aac": "aac", "video/mp4": "mp4", "video/webm": "webm", "video/quicktime": "mov", "video/x-matroska": "mkv",
};

const parse = (url) => { try { return new URL(url); } catch { return null; } };

export const isWebAddress = (url) => /^https?:/i.test(url ?? "");

/** "zip" for a/b.ZIP, else "". */
export function extensionOf(name) {
  return /[^/\\]\.([a-z0-9]{1,10})$/i.exec(name ?? "")?.[1].toLowerCase() ?? "";
}

function nameInAddress(url) {
  const name = parse(url)?.pathname.split("/").pop() ?? "";
  try { return decodeURIComponent(name); } catch { return name; }
}

export const plainType = (mimeType) => (mimeType ?? "").split(";")[0].trim().toLowerCase();

/** `bank.example.com` stands for that site and everything below it, and so does `*.bank.example.com`. */
export function isExcluded(sites, urls) {
  const hosts = urls.map((url) => parse(url?.replace(/^blob:/i, ""))?.hostname).filter(Boolean);
  return sites.map((site) => site.trim().toLowerCase().replace(/^\*\./, "")).filter(Boolean)
    .some((site) => hosts.some((host) => host === site || host.endsWith("." + site)));
}

/**
 * Who should fetch this file: "app", "browser" (the rules leave it there), or "onlyBrowser" (the rules want it, but the app
 * cannot fetch it: a form, or a file the page made itself).
 * `file`: { url, finalURL?, fileName?, mimeType?, size?, method?, page?, referrer? }
 */
export function whoFetches(file, rules) {
  if (!rules?.captures) return "browser";
  const address = file.finalURL ?? file.url;
  const madeByPage = /^(blob|data):/i.test(address);
  if (!isWebAddress(address) && !madeByPage) return "browser";
  if (isExcluded(rules.excludedSites, [file.url, file.finalURL, file.page, file.referrer])) return "browser";
  const type = extensionOf(file.fileName) || extensionOf(nameInAddress(address)) || extensionOf(nameInAddress(file.url)) || TYPES[plainType(file.mimeType)];
  if (!rules.fileTypes.includes(type)) return "browser";
  if (file.size > 0 && file.size < rules.smallestBytes) return "browser";
  return madeByPage || (file.method ?? "GET") !== "GET" ? "onlyBrowser" : "app";
}

/** The file name in a Content-Disposition header, or undefined. */
export function nameInDisposition(value) {
  const encoded = /filename\*\s*=\s*UTF-8'[^']*'([^;]+)/i.exec(value ?? "")?.[1];
  if (encoded) { try { return decodeURIComponent(encoded.trim()); } catch { /* fall back to the plain name */ } }
  const plain = /filename\s*=\s*(?:"((?:[^"\\]|\\.)*)"|([^;]+))/i.exec(value ?? "");
  return (plain?.[1]?.replace(/\\(.)/g, "$1") ?? plain?.[2]?.trim()) || undefined;
}

/** Whether Firefox would save this reply instead of showing it. */
export function isDownload(disposition, mimeType) {
  if (/^\s*attachment/i.test(disposition ?? "")) return true;
  const type = plainType(mimeType);
  return type !== "" && !/^(text|image|audio|video|font|multipart)\/|^application\/(pdf|json|ogg|javascript|ecmascript|(.+\+)?xml|.+\+json|x-javascript)$/.test(type);
}

/** "stream" for a playlist, "file" for something a <video> or <audio> plays directly, else null. Pieces of streams do not count. */
export function mediaKind(url, mimeType, requestType) {
  const type = plainType(mimeType);
  if (/^(application|audio)\/(vnd\.apple\.|x-)?mpegurl$/.test(type) || type === "application/dash+xml") return "stream";
  const path = parse(url)?.pathname ?? "";
  if (/\.(m3u8|mpd)$/i.test(path)) return "stream";
  if (/\.(m4s|cmfv|cmfa)$/i.test(path) || type === "video/iso.segment") return null;
  return requestType === "media" && /^(video|audio)\//.test(type) && type !== "video/mp2t" ? "file" : null;
}

/** The address without what players add each time they load a low-latency live playlist again. */
export function mediaAddress(url) {
  const [address, query] = url.replace(/#.*/, "").split(/\?(.*)/s);
  const rest = query?.split("&").filter((part) => !part.startsWith("_HLS_")).join("&");
  return rest ? `${address}?${rest}` : address;
}

/**
 * The only thing about a page in a private window that the app learns: its site, and that only when `url` is on the same one.
 * The app saves page and referrer with a download, and the address of the file tells the site anyway.
 */
export function ownSite(page, url) {
  const site = parse(page)?.origin;
  return isWebAddress(page) && site === parse(url)?.origin ? site + "/" : undefined;
}

/** What browsers send by default: the whole address on the same site, only the site for others, nothing from https to http. */
export function referrerFor(page, url) {
  if (!isWebAddress(page)) return undefined;
  const { origin, href } = parse(page);
  if (origin === parse(url)?.origin) return href.replace(/#.*/, "");
  return page.startsWith("https:") && url.startsWith("http:") ? undefined : origin + "/";
}
