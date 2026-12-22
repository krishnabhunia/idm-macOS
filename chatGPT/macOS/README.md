# IDM for macOS

A native SwiftUI and AppKit download manager. The main window combines a category and queue sidebar, seven sortable download columns, the transfer inspector, and a file info panel. It follows the Mac’s light or dark appearance. The first launch starts with an empty history.

## Build and run on a Mac

IDM requires macOS 27.0 or later. Build with an Xcode toolchain that supports the macOS 27 deployment target. The app has no third-party package dependencies. From the repository root, run these commands.

~~~sh
cd chatGPT/macOS
./build.sh
open dist/IDM.app
~~~

The build creates an ad hoc signed development app for the Mac’s CPU and four unpacked browser extensions. It does not install extensions or change browser settings. Keep the app in a stable location before registering the browser helper. The CLI build is the supported way to assemble the bundle. Opening `Package.swift` in Xcode is useful for editing and running tests.

**[Browser setup and verification](Browser/README.md)** covers Chrome, Edge, Firefox, and Safari. Safari needs an Apple development signing identity, a shared application group, site permissions, and a running copy of IDM. Firefox temporary add-ons expire when the browser restarts. Publishing a signed and notarized release requires separate distribution credentials.

## Download a file

- Choose **Add URL** or press ⌘N to enter a direct HTTP or HTTPS link. Set the category, destination and description. Choose **Start download** or use **Download later** to pick Main or Night.
- **Cancel** at a browser prompt lets the original browser handle that one download. Cancel in a manual form simply closes it. Once started or queued, a transfer stays in IDM. No transfer controls hand it back to a browser.
- Select a row for details. **Pause** keeps the partial data. **Resume** uses it when the server supports safe byte ranges. **Cancel** and **Delete** request confirmation before discarding unfinished data. **Clear finished** removes history entries only. Saved files are never overwritten or deleted by these actions.
- A failed request can be retried or edited. A 403, 404 or 410 offers **Update link**. Replacing a link starts a fresh attempt to avoid joining data from different files.
- The status tab shows total and per-connection progress. **When finished** supports a notification, revealing the file in Finder, or neither. The Mac may request notification permission.
- Use **Batch** for multiple links, one per line. Use the browser extension on a page to find directly accessible audio and video sources. Review one item or add several from **Media found**. Browser cookies, protected streams and POST bodies are outside the supported transfer flow.

## Queues and limits

Select **Main queue** or **Night queue** in the sidebar, then **Start queue**, **Stop queue**, or **Scheduler**. The scheduler uses the next occurrence of a selected local time. A scheduled start runs once. IDM checks for missed starts on launch and after wake. Closing the window leaves the app running. Quitting pauses active transfers and suspends scheduling until the next launch.

The toolbar **Speed limit** can cap each transfer or divide a combined budget among running transfers. Each file’s **Speed limiter** can set a lower rate. Limits apply across all connections of the file and use decimal MB/s.

## Local data and security

IDM keeps its history and preferences in `~/Library/Application Support/IDM/library.json`. It contains source URLs, which can include sensitive query parameters. The app stores partial segments under `Parts/<UUID>` and transient extension messages under `BrowserInbox`. Safari uses the signed app group for messages. Site logins use macOS Keychain and apply only to HTTPS Basic authentication at the original host and port. A redirected host never receives those credentials.

The engine requests up to eight segments for larger files with validated range support and a strong validator. Other responses use one stream and may need to restart when resumed. The engine validates ranges and lengths, stages the finished file on the target volume, applies the macOS quarantine attribute and publishes without replacing an existing file. Allow free space for both the parts and the final file during assembly. Destinations that cannot store quarantine metadata can fail. HTTP is supported for user-supplied URLs. Prefer HTTPS.

## Verification

Run `./test.sh` with Swift 5.9+, Python 3 for the loopback HTTP fixture, and Node.js 18+ for the browser tests. On a Mac this also builds and verifies the development bundle, type-checks the Safari handler, and tests the app’s prompt decisions with a temporary mailbox. Linux checks the portable Swift targets and browser logic.

For the final Mac check, use direct links you have permission to download.

1. Verify the [browser handoff steps](Browser/README.md#verification-and-removal) separately in each browser. Confirm the same URL triggers a new prompt on a later request.
2. Download a large file from a range-capable server. Pause, quit, relaunch, resume, and compare the saved file with its source. Repeat against a single-stream server. Check **Pause all** and both speed-limit modes.
3. Schedule a Night download, leave a Main download running, and stop Night. Confirm Main is unaffected. Check relaunch after a missed schedule.
4. Check Keychain access on an HTTPS Basic test server, a rejected login, and a redirect to another host. Check Finder, notifications, quarantine metadata, light and dark appearance, and an existing destination name.

