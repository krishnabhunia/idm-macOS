'use strict'
document.getElementById('media').onclick = async () => {
    await browser.runtime.sendMessage({action:'media'})
    window.close()
}
document.getElementById('menu').hidden = !(browser.contextMenus || browser.menus)
browser.storage.local.get(['automatic','manual']).then(prefs => {
    for (const key of ['automatic','manual']) {
        const box = document.getElementById(key)
        box.checked = prefs[key] !== false
        box.onchange = () => browser.storage.local.set({[key]:box.checked})
    }
})
