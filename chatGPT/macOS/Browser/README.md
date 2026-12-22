# Browser integration for IDM on macOS

The app, native browser helper and Safari extension require macOS 27.0 or later. Build IDM.app first, move it to its final location, and open it once. The app bundle must contain both IDMApp and IDMBridge in Contents/MacOS. In IDM Settings, choose the browsers that can send requests. An extension must also be installed and enabled in each browser you choose.

Run these commands from chatGPT/macOS. Building the extensions only writes unpacked files under .build/Browser.

~~~sh
Browser/build.sh
~~~

## Chrome and Edge

1. Open chrome://extensions or edge://extensions and switch on Developer mode.
2. Select **Load unpacked** and pick .build/Browser/Chrome or .build/Browser/Edge. Copy that extension’s 32-letter ID.
3. Run the matching command below, replacing EXTENSION_ID and the app path. The installer registers the bridge for the current Mac user and the specified extension only. Repeat if the app moves or the ID changes.

~~~sh
Browser/install-host.sh Chrome EXTENSION_ID "/Applications/IDM.app"
Browser/install-host.sh Edge EXTENSION_ID "/Applications/IDM.app"
~~~

## Firefox

Open about:debugging#/runtime/this-firefox. Choose **Load Temporary Add-on** and select .build/Browser/Firefox/manifest.json. Register its fixed ID with the following command.

~~~sh
Browser/install-host.sh Firefox "/Applications/IDM.app"
~~~

Temporary Firefox add-ons must be reloaded after a browser restart. A permanent installation requires Mozilla add-on signing.

## Safari

Safari uses a native Safari Web Extension inside a signed copy of the app. The build script creates the extension bundle directly with Xcode command-line tools. Use your Apple development signing identity and team ID. The original app is unchanged. The output path must be new.

~~~sh
security find-identity -v -p codesigning
Browser/Safari/enable.sh TEAMID1234 "Apple Development: Your Name (ID)" \
    dist/IDM.app "$HOME/Applications/IDM.app"
~~~

The app and extension use the same macOS application group, TEAMID1234.com.krishnabhunia.idm.shared, with your actual ten-character team ID. The app bundle ID is com.krishnabhunia.idm. The extension ID is com.krishnabhunia.idm.Safari. The script generates the matching entitlements including App Sandbox for the extension. If your signing configuration requires provisioning profiles, set IDM_APP_PROFILE and IDM_EXTENSION_PROFILE to their paths before running the command. For distribution, use your normal signing, provisioning and notarization workflow.

Quit other copies of IDM, open the signed copy, and keep it running for Safari. In **Safari → Settings → Extensions**, enable **IDM for Safari**. Grant access only on sites where you want the extension. Register the other browsers against this same signed copy if you use them.

The Safari toolbar popup has two independent switches.

- **Ask about direct downloads** intercepts ordinary clicks on links with a download attribute or a supported file extension. Turn it off for manual capture only.
- **Show “Download with IDM” on links** enables the link context menu in Safari versions that support it. Control-click a direct file link and choose **Download with IDM**. Turn it off to remove the command.

Safari cannot pause a browser transfer through the Chromium downloads API. The extension holds an eligible link click before navigation. Cancel replays the link once. For a manual menu request, Cancel opens the original link in a new Safari tab. Safari’s site permissions and download prompts still apply. Script-generated downloads, POST forms, modified clicks, new-window links and links hidden behind server responses can bypass automatic capture. Keep the originating tab open while deciding.

## Using the extensions

- Chrome, Edge and Firefox pause the original download when possible. **Cancel** at the initial prompt resumes that exact download ID. Starting or queuing in IDM cancels the browser’s paused transfer. Once IDM owns it, cancelling in IDM never hands it back to a browser.
- A disabled browser, disconnected bridge or unanswered prompt falls back to the browser. The decision window lasts up to two minutes. If a browser crashes, closes or refuses its own resume request, inspect its Downloads list.
- Only direct HTTP and HTTPS links are supported. Fast downloads can finish before the extension can pause them. IDM does not import cookies, browser credentials, POST data or request headers. Keep session-dependent transfers in the browser.
- To populate **Media found**, open the page and click the IDM extension. In Safari, choose **Media found** from the popup. Then open **Media found** in IDM. The toolbar badge shows the number of links sent, 0 for none, or ! if the action failed. Only direct media sources visible to the current tab are considered. Blob URLs, protected media and streaming playlists are excluded. Page content and browsing history are never scanned in the background.
- The bridge only accepts validated, size-limited messages. A user-private directory stores temporary requests with a unique filename, a lock that expires when the helper exits, and a single decision per request. Download URLs can contain sensitive parameters. Use the extension only on trusted sites. No web server or custom URL scheme is required.

## Verification and removal

Run Browser/test.sh with Swift 5.9 or newer and Node.js 18 or newer. The tests use mock WebExtension APIs, temporary native-host registrations under a disposable home directory, and real file-based mailbox decisions. On macOS the script also checks the Safari handler’s Swift types.

For a real Mac check, use a large direct download you are authorized to retrieve. Cancel at the first IDM prompt and verify one browser transfer and no IDM entry. Click the same URL again and choose Download later. Confirm there is one IDM queue entry and the browser transfer has stopped. Start it, pause, resume and cancel in IDM. The browser should stay idle. Repeat for each enabled browser, then check a page with a direct audio or video source using Media found.

Disable or remove the extension from the browser. Remove a registered native host with Browser/install-host.sh --remove Chrome, substituting Edge or Firefox as needed. Safari has no separate host registration.
