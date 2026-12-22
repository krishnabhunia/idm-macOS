# Browser extension

Sends downloads, links and videos from Chrome, Edge, Brave and Firefox to the app. Plain JavaScript, no packages to install.

| Command | What it does |
|---|---|
| `npm run build` | Writes `dist/chromium` and `dist/firefox`. `node scripts/build.mjs <folder>` writes them somewhere else |
| `npm test` | Runs the tests with a small stand-in for the browser |
| `npm run build && npm run smoke` | Tries the built extension in a real Chromium. Needs Playwright |

| File in `src` | What it does |
|---|---|
| `main.js` | Connects the browser's events with the parts below |
| `app.js` | The connection to the app, through the helper program |
| `capture.js` | Takes downloads over |
| `rules.js` | Decides which files to take, without using the browser |
| `media.js` | Finds video and audio |
| `links.js` | Right-click menu and lists of links |
| `state.js` | What must survive while the background script is stopped |
| `content.js`, `popup.*`, `ui.js` | What you see on pages and under the toolbar button |

The messages are described at the top of `BridgeMessages.swift` in the app. `key` in `manifests/chromium.json` is a public key: it
gives the extension the same id everywhere, and the app's helper file allows only that id. Do not change it.

How to install the extension: [browser-setup.md](../../docs/browser-setup.md).
