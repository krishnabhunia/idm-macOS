# Connect your browsers

| Browser | Works? | How the extension gets in |
|---|---|---|
| Chrome, Edge, Brave | Yes | You load a folder. Developer mode must stay on |
| Firefox 140 or newer | Yes | You sign the extension once with a free Mozilla account |
| Safari | No | See [Why not Safari?](#why-not-safari) |

First move the app to **Applications**, then open it once. Browsers remember where the app is.

## Chrome, Edge and Brave

| Step | What to do |
|---|---|
| 1 | In the app, open **Settings > Browsers** and choose **Set up…** next to your browser |
| 2 | Choose **Open page**. If nothing opens, type the address below into the browser |
| 3 | Turn on **Developer mode**, and leave it on. Without it the browser switches the extension off |
| 4 | Choose **Show folder** in the app. In the browser, click **Load unpacked** and choose that folder. You can also drag it from Finder onto the page |
| 5 | Back in the app, wait for the three ticks (up to half a minute), then choose **Send a test download** |

| Browser | Address of the extensions page |
|---|---|
| Chrome | `chrome://extensions` |
| Edge | `edge://extensions` |
| Brave | `brave://extensions` |

Good to know:

- Keep the folder where it is. The browser reads it at every start, and the app updates it for you.
- After an update of the app, restart the browser to get the new extension.
- For private windows, open **Details** of the extension and turn on **Allow in Incognito** (Edge: **Allow in InPrivate**, Brave: **Allow in Private**). See [Private windows](#private-windows).

## Firefox

Firefox keeps only extensions signed by Mozilla. Signing is free, and the extension is not published.

### Sign it (once for each version)

| Step | What to do |
|---|---|
| 1 | Install [Node.js](https://nodejs.org) 20.15 or newer |
| 2 | In Terminal, go to `claude/common/browser-extension` and run `npm run build` |
| 3 | Run `cd dist/firefox && zip -r ../firefox.zip .` |
| 4 | Sign in at [addons.mozilla.org/developers](https://addons.mozilla.org/developers/) and choose **Submit a New Add-on** |
| 5 | Choose **On your own**, not "On this site" |
| 6 | Upload `dist/firefox.zip`. One warning about Firefox for Android is fine |
| 7 | When asked about source code tools such as minifiers, answer **No** |
| 8 | Wait for Mozilla's email, then download the signed `.xpi` file |
| 9 | Rename it to `firefox-signed.xpi` and put it in the folder below |

```
~/Library/Application Support/Mac Internet Files Download Manager/BrowserExtension/
```

In Finder, choose **Go > Go to Folder…** and paste that path. Create the `BrowserExtension` folder if it is not there.

For a new version, first raise `version` in `manifests/firefox.json`: Mozilla takes each number only once.

### Install it

| Step | What to do |
|---|---|
| 1 | In the app, open **Settings > Browsers** and choose **Set up…** next to Firefox |
| 2 | Choose **Install in Firefox**, then **Add** in Firefox |
| 3 | Allow it on all sites when Firefox asks |
| 4 | Back in the app, choose **Send a test download** |

For private windows, tick **Allow extension to run in private windows** when Firefox asks. See
[Private windows](#private-windows).

## What the extension may do

| It asks for | Because |
|---|---|
| All sites | Downloads and videos can be on any site |
| Cookies | Files behind a login need them. They are read only for a file or video the app looks at, sent only to the app on this Mac, and never stored |
| Downloads | To stop the browser's own copy after the app has taken the file |
| Native apps | To talk to the app |

## Private windows

Browsers keep the extension out of private windows, so nothing there goes to the app until you allow it. If you do:

| The app | |
|---|---|
| Does not get | The address of the page |
| Uses, but never saves | Cookies |
| Keeps in its list until you remove the download | The file's own address and its name. A video is named after the title of its page |

Some sites give a file only to a browser that says which page it comes from. After a normal click in a
private window such a file stays in the browser. Such a video is not offered, and a right-click on such a link may not work.

## When something does not work

| You see | Try |
|---|---|
| "Turned off in browser" | Turn on the extension, and Developer mode, on the extensions page |
| "The app was moved" | Choose **Repair connections** |
| "Mac Internet Files Download Manager isn’t open" | Open the app. The browser saves the file itself in the meantime |
| "Only the browser can download this file" | Nothing is wrong. The file comes from a form or was made by the page, so only the browser has it |
| The browser saves a small file itself | Nothing is wrong. Lower the smallest size in **Settings > Browsers**, or right-click the link |
| "Allowed on all sites" has no tick | Click the extension's toolbar button and choose **Allow on all sites** |

## Why not Safari?

Safari keeps only extensions signed with a paid Apple Developer account, and this app is made without one. With Safari you can still:

- copy a link and choose **Add URL**,
- drag a link into the main window,
- turn on **Watch the clipboard for download URLs** in **Settings > General**.
