# User guide

Mac Internet Files Download Manager, version 1. It needs a Mac with macOS 27.

- [Install](#install)
- [Everyday use](#everyday-use)
- [Queues, schedules and sleep](#queues-schedules-and-sleep)
- [Video, audio and FFmpeg](#video-audio-and-ffmpeg)
- [Where data is kept](#where-data-is-kept)
- [Remove the app](#remove-the-app)
- [Connect your browsers](browser-setup.md) (a guide of its own)

## Install

### Way 1: build it on your Mac

You need [Xcode 27](https://developer.apple.com/xcode/) and [Node.js](https://nodejs.org) 20.15 or newer.

| Step | What to do |
|---|---|
| 1 | In Terminal, go to the folder `claude/macOS` |
| 2 | Once: run `scripts/make-signing-identity.sh`. See [One signing identity](#one-signing-identity) |
| 3 | Run `scripts/build-app.sh`. The app is then in `build` |
| 4 | Drag the app to **Applications** and open it |

macOS shows no warning, because the app was made on this Mac.

### Way 2: take the app that GitHub built

| Step | What to do |
|---|---|
| 1 | On GitHub, open the pull request, then **Checks** and **Claude macOS app** |
| 2 | Under **Artifacts**, download `mac-internet-files-download-manager`. GitHub keeps it for 30 days |
| 3 | Open the zip file, and the zip file inside it |
| 4 | Drag the app to **Applications** |
| 5 | Open it. macOS now shows the warning below |

### The macOS warning

This app has no certificate from Apple: that needs a paid account. So macOS stops a copy from the internet at its first start and
says that it can't check the app.

| Step | What to do |
|---|---|
| 1 | In the warning, choose **Done**, not "Move to Trash" |
| 2 | Open **System Settings > Privacy & Security** and scroll down to **Security** |
| 3 | Choose **Open Anyway** next to the name of the app, and confirm with your password |

You do this once for each copy. Only do it for a copy that you built or that comes from your own repository.

### First start

| You see | Why |
|---|---|
| macOS says that the app was added to the login items | It opens when you log in, so schedules and browsers work. You can switch it off in **Settings > General** |
| A question about notifications, at the first finished or failed download | Without it no notifications appear. Everything else works |
| "Add your first download" | Choose **Add URL**, or **Connect a browser** |

Put the app in **Applications** before you connect a browser: browsers remember where it is. If you move it later, the app offers
**Repair connections**.

### One signing identity

macOS remembers permissions and Keychain access by the signature of an app. Without an identity of your own, each build is a new app
for macOS, and it asks everything again.

| Question | Answer |
|---|---|
| How do I make it? | Run `scripts/make-signing-identity.sh` once. macOS asks for your password |
| What does it do? | It makes a certificate, "Mac Internet Files Download Manager Local", in your login keychain. It is valid for 10 years, and only this Mac trusts it |
| And then? | `scripts/build-app.sh` finds and uses it by itself. At the first build macOS asks to use the key: choose **Always Allow** |
| How do I keep it? | Do not delete the certificate or its key in Keychain Access. Running the script again changes nothing while they are there |
| Can I use another one? | Yes: `SIGN_IDENTITY="its name" scripts/build-app.sh` |

It does not remove the macOS warning on other Macs.

### Update

| Step | What to do |
|---|---|
| 1 | Quit the app. Downloads continue after the next start |
| 2 | Build it again, and replace the app in **Applications** |
| 3 | Open it. If macOS asks for access to Keychain, choose **Always Allow** |
| 4 | Restart Chrome, Edge or Brave, so they load the new extension. Firefox needs a [newly signed file](browser-setup.md#firefox) |

## Everyday use

| You want to | Do this |
|---|---|
| Download one file | **Add URL** (Command-N), paste a link in the list (Command-V), or drag a link into the main window |
| Download from the browser | Click the link as usual. Files of the types in **Settings > Categories** come to the app when they are 1 MB or larger. You can change this size in **Settings > Browsers** |
| Take a file the rules leave out | Right-click the link, **Download with Mac Internet Files Download Manager** |
| Take many links of a page | Select them and choose **Download selected links**, or right-click the page and choose **Download all links on this page…** |
| Take numbered files, such as `photo01` to `photo99` | **Batch > Numbered URLs…** |
| Take links from a text | Copy it, then **Batch > Links from the clipboard…** |
| Pause or resume | Select the file and press Space |
| See speed and connections | Double-click a file that is not finished |
| Go slower | **Speed limit** in the toolbar for all, or right-click a file and choose **Limit speed…** |
| Continue after "URL expired" | **Refresh URL…**, then get the link again from its page |
| Save a login for a site | **Settings > Site logins**. It is only sent encrypted. For a site without HTTPS, type `http://` in front of its name |
| Remove a file from the list | Press Command-Delete. The app asks first, and also whether finished files go to the Trash |

| Good to know | |
|---|---|
| Folders | Files are sorted into Compressed, Documents, Music, Programs and Video in your Downloads folder. Anything else goes to Downloads itself |
| "Download file info" | The app already fetches while this window is open. **Cancel** deletes what it has |
| "Download later" | Without a queue the file waits until you press **Resume** |
| Closing the main window | Downloads continue. **Settings > General** can change that |
| Quitting | Downloads continue after the next start. If a server can't resume, the app asks first, because that part would be lost |

## Queues, schedules and sleep

A queue downloads its files one after another or a few at a time. The **Main queue** is always there and normally runs, so a file you
put into it starts as soon as it is its turn.

| Step | A queue for the night |
|---|---|
| 1 | **Scheduler > New queue…** |
| 2 | On **Schedule**, tick **Start at** and **Stop at**, and pick the days |
| 3 | Put files in: choose the queue under **Download later**, or drag files onto it |
| 4 | If you like, pick what happens **When the queue is done** |

| Situation | What happens |
|---|---|
| Files are downloading | The Mac stays awake, but its screen may switch off. **Settings > Connection** can change that |
| A queue is waiting for its start time | The Mac may sleep, unless you tick **Keep the Mac awake until this queue has run** |
| You close the lid or choose Sleep | The Mac sleeps. Downloads continue when it wakes |
| The Mac sleeps at the start time | The app can't wake it. The queue starts at wake-up, but only before its stop time |
| It wakes after the stop time | The bottom bar says that the queue was missed. Click it to run the queue now or wait for the next time |
| The app is not open | Nothing starts until you open it. Keep **Open the app when I log in** switched on |
| **When all downloads finish** is set in the bottom bar | A window counts down from 60 seconds before the Mac sleeps or shuts down. You can stop it |

The first time you choose **Shut down the Mac**, macOS asks whether the app may control "loginwindow". Allow it.

## Video, audio and FFmpeg

Play the video in a connected browser. Then choose a quality on the **Download this video** panel, under the extension's toolbar
button, or in **Media found**.

| Works | Does not work |
|---|---|
| Ordinary video and audio files | Protected video (DRM), such as Netflix |
| Unprotected streams (HLS and DASH) | Live broadcasts, until they have ended |
| | YouTube and some other sites that build their streams in their own way |

Most videos need nothing else. For some streams the app uses FFmpeg, a free program. If you use [Homebrew](https://brew.sh), run
`brew install ffmpeg`. The app finds it by itself in the folders of Homebrew and MacPorts.

| Stream | Without FFmpeg | With FFmpeg |
|---|---|---|
| MP4 pieces | `.mp4` | `.mp4` |
| MPEG-TS pieces | `.ts` | `.mp4` |
| MPEG-TS or WebM with separate sound | The download stops and says that it needs FFmpeg | `.mp4` or `.webm` |

Nothing is encoded again, so the quality stays the same. macOS can't play every `.ts` or `.webm` file; the free player VLC can.

## Where data is kept

Everything stays on this Mac. The app sends nothing to its makers.

| What | Where |
|---|---|
| Finished files | The category folders in your Downloads folder, or the folder you chose |
| The list, queues and settings | `~/Library/Application Support/Mac Internet Files Download Manager/state.json` |
| Unfinished downloads | `Parts` in the same folder. If your Mac's disk was full and you chose a folder on another disk: the hidden folder `.Mac Internet Files Download Manager` in that folder |
| The browser extension | `BrowserExtension` in the same folder |
| Passwords | Your login keychain, under the name of the app |
| Window places and which browsers are connected | `~/Library/Preferences/io.github.krishnabhunia.mac-internet-files-download-manager.plist` |
| The helper file for each browser | `NativeMessagingHosts` in the browser's folder, see [Remove the app](#remove-the-app) |

| Private things | |
|---|---|
| Cookies | Only in memory while they are needed, never on disk. After a restart, a file behind a login may need **Refresh URL…** |
| The page a file came from | Saved with the download, so you can go back to it |
| Private windows | The extension does not work there until you allow it. Then the app does not get the address of the page, but the file's own address and name stay in the list until you remove them. See [Private windows](browser-setup.md#private-windows) |

## Remove the app

| Step | What to do |
|---|---|
| 1 | In **Settings > General**, switch off **Open the app when I log in** |
| 2 | Remove saved logins in **Settings > Site logins**, or later in Keychain Access: search for the name of the app |
| 3 | Remove the extension in each browser |
| 4 | Remove unfinished downloads from the list. This also deletes their data on other disks |
| 5 | Quit the app and drag it from **Applications** to the Trash |
| 6 | In Finder, choose **Go > Go to Folder…** and delete the things below |
| 7 | If you made a signing identity, delete "Mac Internet Files Download Manager Local" and its key in Keychain Access |

| Delete | Used by |
|---|---|
| `~/Library/Application Support/Mac Internet Files Download Manager` | The app. This also deletes unfinished downloads |
| `~/Library/Preferences/io.github.krishnabhunia.mac-internet-files-download-manager.plist` | The app |
| `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/io.github.krishnabhunia.mac_internet_files_download_manager.json` | Chrome and Brave |
| `~/Library/Application Support/Microsoft Edge/NativeMessagingHosts/io.github.krishnabhunia.mac_internet_files_download_manager.json` | Edge |
| `~/Library/Application Support/Mozilla/NativeMessagingHosts/io.github.krishnabhunia.mac_internet_files_download_manager.json` | Firefox |

Your downloaded files stay where they are.
