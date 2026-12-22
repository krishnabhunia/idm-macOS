'use strict'

// Safari does not expose Chromium's downloads pause/resume API. Hold only
// ordinary, unmodified direct link clicks. Every failure replays one link.
// An untrusted replay bypasses this listener and subsequent real clicks
// still get the normal IDM prompt.
function installSafariLinks(doc, api) {
    if (api.extension?.inIncognitoContext) return
    let automatic = !api.storage
    if (api.storage) {
        api.storage.local.get('automatic').then(prefs => { automatic = prefs.automatic !== false })
        api.storage.onChanged.addListener(changes => {
            if ('automatic' in changes) automatic = changes.automatic.newValue !== false
        })
    }
    doc.addEventListener('click', async event => {
        if (!automatic || event.defaultPrevented || !event.isTrusted || event.button !== 0 ||
            event.ctrlKey || event.shiftKey || event.metaKey || event.altKey) return
        const link = event.target.closest?.('a[href]')
        if (!link || (link.target && link.target !== '_self')) return
        const url = new URL(link.href, doc.baseURI)
        if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) return
        if (!link.hasAttribute('download') && !/\.(?:dmg|pkg|zip|gz|bz2|rar|7z|xz|iso|mp4|mov|webm|mp3|flac|m4a|pdf)$/i.test(url.pathname)) return
        for (const key of url.searchParams.keys()) {
            if (/^(password|passwd|token|access_token|refresh_token|api_key|apikey|authorization|auth|cookie|sessionid)$/i.test(key)) return
        }
        url.hash = ''
        const original = url.href
        const fallback = doc.createElement('a')
        fallback.href = link.href
        fallback.referrerPolicy = link.referrerPolicy
        fallback.hidden = true
        if (link.hasAttribute('download')) fallback.download = link.download
        event.preventDefault()
        let accepted = false
        try {
            accepted = (await api.runtime.sendMessage({action:'link',url:original,filename:link.download})) === true
        } catch { /* disconnected handler */ }
        if (!accepted) {
            doc.documentElement.appendChild(fallback)
            try { fallback.click() } finally { fallback.remove() }
        }
    })
}

if (typeof module !== 'undefined') module.exports = {installSafariLinks}
else installSafariLinks(document, browser)
