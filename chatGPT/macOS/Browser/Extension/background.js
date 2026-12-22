'use strict'

// A capture belongs to the browser's original download ID, never to the URL.
// Resuming it fires onChanged, not onCreated, so a second request for the
// same file gets a fresh decision.
function safeURL(value) {
    try {
        const url = new URL(value)
        if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) return null
        for (const key of url.searchParams.keys()) {
            if (/^(password|passwd|token|access_token|refresh_token|api_key|apikey|authorization|auth|cookie|sessionid)$/i.test(key)) return null
        }
        url.hash = ''
        return url.href.length <= 8192 ? url.href : null
    } catch { return null }
}

function fileName(value) {
    return String(value || '').split(/[\\/]/).pop().replace(/[:\u0000-\u001f\u007f]/g, '').slice(0, 120)
}

// This function is serialized into the active tab only after the user clicks
// Media found. No network requests, background history, or cookie inspection.
function visibleMedia() {
    const found = []
    for (const node of document.querySelectorAll('audio,video,a[download]')) {
        if (node.mediaKeys) continue
        if (node.tagName === 'A') {
            if (/\.(mp4|m4v|webm|mp3|flac|m4a|mov|wav|ogg|aac)(?:[?#]|$)/i.test(node.href)) {
                found.push({url: node.href, filename: node.download})
            }
        } else {
            for (const source of [node, ...node.querySelectorAll('source[src]')]) {
                if (/mpegurl|dash\+xml/i.test(source.type || '')) continue
                const url = source.currentSrc || source.src
                if (!url || !/^https?:/i.test(url) || /\.(m3u8|mpd)(?:[?#]|$)/i.test(url)) continue
                const quality = node.videoHeight && url === node.currentSrc ? node.videoHeight + 'p' : undefined
                found.push({url, quality, type: source.type})
            }
        }
        if (found.length >= 100) break
    }
    return found
}

function attachIDM(api, browserName) {
    const safari = browserName === 'Safari'
    const host = 'com.krishnabhunia.idm'
    const busy = new Set()

    async function submit(action, files) {
        const message = {action, files, browser: browserName}
        try {
            if (safari) return (await api.runtime.sendNativeMessage(host, message))?.accepted === true
            // A native port keeps a Chromium MV3 service worker alive while the
            // user is deciding. The helper processes one message then exits.
            return await new Promise(resolve => {
                const port = api.runtime.connectNative(host)
                port.onMessage.addListener(reply => {
                    resolve(reply?.accepted === true)
                    port.disconnect()
                })
                port.onDisconnect.addListener(() => {
                    void api.runtime.lastError
                    resolve(false)
                })
                port.postMessage(message)
            })
        } catch { return false }
    }

    async function capture(item) {
        const id = item.id
        const url = safeURL(item.finalUrl || item.url)
        if (!url || !Number.isInteger(id) || busy.has(id) || item.incognito || item.byExtensionId ||
            item.paused || item.state !== 'in_progress' || (item.danger && item.danger !== 'safe')) return
        busy.add(id)
        let paused = false
        let accepted = false
        try {
            await api.downloads.pause(id)
            paused = true
            const [current] = await api.downloads.search({id})
            if (!current?.paused || current.state !== 'in_progress' || current.canResume === false ||
                (current.danger && current.danger !== 'safe')) return
            const target = safeURL(current.finalUrl || current.url || url)
            if (!target) return
            const file = {url: target}
            if (current.filename) file.filename = fileName(current.filename)
            if (Number.isSafeInteger(current.totalBytes) && current.totalBytes > 0) file.size = current.totalBytes
            accepted = await submit('download', [file])
            if (accepted) await api.downloads.cancel(id)
        } catch {
            // Small transfers can finish before pause. Never create a second
            // browser download, even if the original is already gone.
        } finally {
            if (paused && !accepted) {
                try { await api.downloads.resume(id) } catch { /* already closed */ }
            }
            busy.delete(id)
        }
    }

    async function media(tab) {
        if (!tab || !Number.isInteger(tab.id) || tab.incognito) return
        let badge = '0'
        try {
            const results = await api.scripting.executeScript({target: {tabId: tab.id}, func: visibleMedia})
            const unique = new Map()
            let budget = 100000
            for (const candidate of results[0]?.result || []) {
                const url = safeURL(candidate.url)
                if (!url || unique.has(url)) continue
                const filename = fileName(candidate.filename || new URL(url).pathname) || 'Media'
                const mime = String(candidate.type || '').split(';')[0].split('/')[1]
                const format = (mime || filename.match(/\.([A-Za-z0-9]{1,12})$/)?.[1] || 'MEDIA').toUpperCase().slice(0, 16)
                const file = {url, filename, format, quality: candidate.quality}
                budget -= new TextEncoder().encode(JSON.stringify(file)).length + 1
                if (budget <= 0 || unique.size >= 50) break
                unique.set(url, file)
            }
            if (unique.size) badge = (await submit('media', [...unique.values()])) ? String(unique.size) : '!'
        } catch { badge = '!' }
        try { await api.action.setBadgeText({tabId: tab.id, text: badge}) } catch { /* tab closed */ }
    }

    api.action.onClicked.addListener(media)
    if (safari) {
        const menus = api.contextMenus || api.menus
        if (menus && api.storage) {
            const syncMenu = async () => {
                await menus.removeAll()
                const {manual} = await api.storage.local.get('manual')
                if (manual !== false) menus.create({
                    id: 'idm-link', title:'Download with IDM', contexts:['link'],
                    targetUrlPatterns:['https://*/*','http://*/*']
                })
            }
            api.runtime.onInstalled.addListener(syncMenu)
            api.runtime.onStartup?.addListener(syncMenu)
            api.storage.onChanged.addListener(changes => {
                if ('manual' in changes) syncMenu()
            })
            menus.onClicked.addListener(async (info, tab) => {
                if (info.menuItemId !== 'idm-link' || !tab || tab.incognito) return
                const url = safeURL(info.linkUrl)
                if (url && !(await submit('download', [{url}]))) {
                    // This menu action has no default click to resume. Opening
                    // the original link does not trigger the link-click listener.
                    await api.tabs.create({url})
                }
            })
        }
        api.runtime.onMessage.addListener((request, sender, respond) => {
            if (sender.id && sender.id !== api.runtime.id) return
            if (request?.action === 'media' && sender.url === api.runtime.getURL('popup.html')) {
                api.tabs.query({active:true,currentWindow:true}).then(([tab]) => media(tab)).then(
                    () => respond(true), () => respond(false))
                return true
            }
            if (!sender.tab || sender.tab.incognito || request?.action !== 'link') return
            const url = safeURL(request.url)
            if (!url) { respond(false); return }
            const file = {url}
            if (request.filename) file.filename = fileName(request.filename)
            submit('download', [file]).then(respond)
            return true
        })
    } else {
        api.downloads.onCreated.addListener(capture)
    }
}

// The build script appends the browser-specific entry point.
if (typeof module !== 'undefined') module.exports = {attachIDM, safeURL, visibleMedia}
