# Developing XLauncher

> [!TIP]
> **Stuck?** Let an AI coding agent help, such as [Claude Code](https://claude.com/claude-code) or [opencode](https://opencode.ai) (free). Open it in this folder and say what you want, for example *"Set up this project and build it"*. It reads [AGENTS.md](../AGENTS.md).

Everything is built on Linux. Windows works through WSL, which xtool supports, but nobody has tried this project there yet.

## Build it

```bash
./setup.sh
```

It checks your tools and says how to install any that are missing, then builds and offers to install. Run it again any time: it skips what is done. You need [Swift](https://swift.org/install/linux/), [xtool](https://github.com/xtool-org/xtool) with its Darwin SDK set up, `usbmuxd` and `libimobiledevice`. By hand, the same steps are:

```bash
vendor/fetch.sh                               # once: one library too big for git
cp tools/local.env.example tools/local.env    # once: fill in your iPhone and team
./build.sh                                    # makes XLauncher.ipa
bash check/run.sh                             # tests
cargo run --release --manifest-path tools/installer/Cargo.toml -- install XLauncher.ipa
```

## Make an app for it

An app is a normal [xtool](https://xtool.sh) project. `Apps/Notes` is the simplest example.

```bash
xtool new MyApp --skip-setup && cd MyApp
# write Swift in Sources/MyApp
xtool dev build --ipa                         # makes xtool/MyApp.ipa
```

Send the `.ipa` to the iPhone and install it with +, or run `tools/phone install xtool/MyApp.ipa` with debug mode on. Easier: open the folder in VS Code with the extension from `tools/vscode` and press Ctrl+F5, which builds, installs and opens it.

On Windows the extension runs `wsl --cd <folder> -- bash -lc "xtool dev build --ipa"`, so set up xtool in WSL as on Linux, and keep the app in a folder WSL can reach (any Windows folder works through `/mnt/c`). The iPhone itself is reached from Windows, through Apple's USB service that comes with iTunes or Apple Devices. The extension carries `phone-control.exe` when it is packaged on Windows (`npm run package` needs Rust there).

| To get | Do this |
|---|---|
| JIT turned on when installed | Add `XLauncherNeedsJIT` = true to `Info.plist`. Known emulators are listed in `IPAApp.jitApps` |
| A line in XLauncher's widgets | Write `{"title": "...", "text": "..."}` to the file named by the `XLAUNCHER_WIDGET` environment variable. It is in your app's own data folder |
| Notifications | Schedule local ones as usual. Remote push does not work inside XLauncher |
| Camera, location and so on | Ask iOS as usual. XLauncher asks the user for your app first |

For generating code, see `Apps/Gloom/Sources/GloomCore/jit.c` and [StikJIT's guide](https://github.com/StikDebug/StikJIT/blob/main/INTEGRATION.md).

## Where things are

| Folder | What it is |
|---|---|
| `Sources/` | XLauncher's interface (Swift) |
| `Engine/` | Calls LiveContainer's unpacking and signing code |
| `Guest/` | Added to every app inside: floating button, permission prompts, JIT, widget news |
| `Debugger/` | Turns on JIT. Runs in LiveContainer's helper process, because a process cannot debug itself |
| `Sources/Metadata.appintents` | Describes the Open App action for Shortcuts (`OpenAppIntent.swift`). Written by hand, like the widget's |
| `Widget/` | The Home Screen widgets. `Metadata.appintents` is written by hand, because the Xcode tool that makes it only runs on a Mac. `build.sh` stops when a type in it no longer exists |
| `Apps/` | Example apps: Notes, Atlas (maps and weather), Gloom (a shooter that needs JIT), Tune (music that keeps playing in the background) |
| `vendor/` | LiveContainer, repackaged by `prepare.sh`, and StikJIT |
| `tools/phone` | Controls an iPhone over USB |
| `tools/vscode/` | The VS Code extension that runs apps on the iPhone, shows its screen and the app's output |
| `tools/installer/` | `xlauncher`, the computer's program: signs in, signs, installs, renews. `install.sh` and `install.ps1` download it from the release |
| `tools/renew/` | Signs again whenever the iPhone is plugged in |
| `check/` | Tests that run on the PC |

LiveContainer's startup code loads its interface from `Frameworks/LiveContainerSwiftUI.framework` and calls `main`. `build.sh` puts XLauncher's interface there and keeps the original next to it as `LCInterface.framework`. LiveContainer itself is not recompiled.

To update LiveContainer, download its official `LiveContainer.ipa`, run `vendor/prepare.sh` on it, and test JIT and installing again: both use its internal functions.

## Developer tools

Turn on **Settings > Developer** in XLauncher. The Apps page then also shows a **Developer** section: the example apps start there, and any app can be moved in or out with **Developer app** in its touch-and-hold menu. **Developer tools** has:

- **Debug mode**, for `tools/phone` below.
- **Show stats**: a box you can drag over every app, with FPS, memory, CPU, threads, pid, helper or main process, and JIT.
- **Monitor**: CPU per core, memory, battery, heat, network, storage and the open apps, live. Power use, battery health and cycles come through the JIT connection (`Debugger/Battery.swift`), so they need the loopback VPN. iOS gives apps only four heat levels, no degrees, and hides other apps' processes.
- **Debug info**: versions, signing, JIT and the open apps. **Copy all** copies it for a bug report, without anything secret.
- **Logs**: XLauncher's own log and what each app printed to stdout and stderr, with Share.
- **Test apps**: `./build.sh --test-apps` builds every app in `Apps/` and puts it in XLauncher.ipa, to install or update with one tap. A normal build leaves them out.
- Restart XLauncher, clear the switcher's pictures, and a crash test.

Apps in the switcher's helper process cannot read XLauncher's folder, so while Developer is on XLauncher puts `Library/XLauncher-developer.plist` in each app's data folder. `Guest/Developer.m` and `Guest/Memory.m` read it. With Developer off nothing extra runs.

## Control an iPhone from the PC

With debug mode on in XLauncher (Developer tools), `tools/phone` can tap, scroll, type and take screenshots. Run it without arguments for all commands. The first run needs Rust.

```bash
tools/phone image                             # once after every restart
tools/phone do "open" "tap Settings" "until Running apps" "see"
tools/phone do "scroll down 0.5" "still" "shot page.png"
```

`see` and commands that take a text, such as `tap Settings`, read the screen with `tesseract` and its English data. On the Home Screen they give every icon at its place, also those `tesseract` misses, from iOS's list of icons and their grid (measured on an iPhone 15 Pro Max, `elements.rs`). A tap on the name below an icon does not open the app.

`where` and `tree` need no picture: they ask the service behind Xcode's Accessibility Inspector.

`tools/phone serve` shows the screen live in a browser and takes touches, also on Windows: [device-protocol.md](device-protocol.md).

Debug mode shows the PC everything on screen. Turn it off when you are done.

## Renew automatically

For a checkout in `~/Projects/XLauncher` (otherwise change the path in the service):

```bash
cp tools/renew/xlauncher-renew.{service,path,timer} ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now xlauncher-renew.path xlauncher-renew.timer
```

`renew.sh` runs `~/.local/bin/xlauncher`: put it there with `install.sh`, or build it (`cargo build --release` in `tools/installer`) and copy it.

## The computer's program

`tools/installer` is one Rust program for Linux and Windows on top of [isideload](https://github.com/nab138/isideload) (sign-in, certificates, signing) and [idevice](https://github.com/jkcoxson/idevice) (USB). `apple.rs` is the account, `phone.rs` the iPhone, `main.rs` the commands. It has its own flow instead of isideload's `install_app`, for these reasons:

- **The bundle ID stays** what the installed XLauncher has, `XTL-TEAM.com.example.XLauncher` for a new one. Another ID makes a second, empty XLauncher. When the installed one belongs to another team, it stops.
- **App IDs and profiles** come from the JSON API and have xtool's names, as on the iPhone (below).
- **Each part gets only its own Keychain group**, as from xtool. With LiveContainer's list of groups in front, new logins would land in another group and be gone after a renewal on the iPhone.
- **It never revokes**: it looks for the certificate by its key, asks for a new one only when there is none, and stops when Apple has no room.
- **A sign-in starts with a new anisette machine.** For one that was made under other version numbers Apple answers -22410, "Try again". Saved tokens go on working with theirs. For an account that does not exist Apple answers -1, "Unexpected response from IDMS Server".
- **Some anisette servers answer and still cannot make a machine** (502), so it tries each until one really works.

Its data is in `~/.local/share/xlauncher` (`%LOCALAPPDATA%\xlauncher`): the token, the anisette machine, the signing key and the last `.ipa`. The first time it takes these over from xtool (`~/.config/xtool/data`) when they are there, so both use one certificate. After an install it writes `certificate.p12`, `pc-signin.json` and, when there is none, `pairing.plist` into `Library/XLauncher`; `Launcher.activate` takes the first two in and deletes them.

`XL_UDID` picks one of several iPhones. To test the Windows build on Linux: `socat TCP-LISTEN:27015,bind=127.0.0.1,fork UNIX-CONNECT:/var/run/usbmuxd`, then run the `.exe` with Wine.

## Releases and the updater

XLauncher looks for a newer GitHub release when it starts, every 15 minutes while it runs, and when iOS gives it background time. A newer tag replaces the day counter on the Apps page and posts a notification. **Download and install** signs the new build on the iPhone with the imported certificate and the profiles of the installed copy (`Engine/Sign.m`), then installs it over XLauncher through the loopback VPN (`Debugger/SelfInstall.swift`). iOS closes XLauncher at the end; apps and data stay. It needs the certificate, the pairing file and the VPN, as JIT does. When it fails, installing from the PC still works.

```bash
tools/release.sh v1.2.0 notes.md            # tag, build with our apps inside, publish on GitHub
tools/release.sh --local v1.2.0 notes.md    # only build into release/
```

To test without publishing, copy `release/` into XLauncher's folder (`tools/phone` copies files) and set **Update source** in the Developer section's **Updater** to `~/Library/XLauncher/release/latest.json`, or serve it with `python3 -m http.server` and give the link (the PC's firewall must let the iPhone in). **Developer tools > Reinstall this version** runs the install part alone.

Release builds carry our own apps (`Apps/*`) in `TestApps`. XLauncher installs each new or changed one into the Developer section; one the user deleted comes back only when it changes.

## Renewing on the iPhone

Signed in (Updater > **Automatic renewal**), XLauncher renews itself when its profile has under 2 days left, at most once a day, when it comes to the front or gets background time (`Renewal.swift`). It signs in like Xcode (`AppleAuth.swift`, SRP in `SRP.swift` on `vendor/BigUInt.swift`), gets anisette data from a helper server (`Anisette.swift`, anisette-v3), asks Xcode's developer services (`DeveloperServices.swift`) for fresh profiles of the App IDs this install already has, and installs a copy of itself with them through `SelfUpdate`. It checks first that the imported certificate is still on the account and in the new profiles. It never creates App IDs or certificates and never revokes one; when the certificate is gone, re-import it from the PC.

**App IDs and profiles come from the JSON API** (`services/v1`), as in xtool. The older plist API stops listing a free account's App IDs 7 days after they were made, and gives no more profiles for them, although they still exist and work. The iPhone also leaves the team after 7 days: `Renewal.swift` adds it again, and `newProfile` waits, as Apple answers "There are no current IOS devices on this team" (409) for some seconds after that. The profile keeps xtool's name, `XTL profile ID`, so the PC and the iPhone replace each other's.

**"Your account information was entered incorrectly" (-20970) with the right password**: since 25 December 2026 Apple turns down a sign-in that does not name the app it is for. `GrandSlam.swift` sends `capp`, and `AppleAuth.swift` the headers `X-Apple-Client-App-Name` and `X-Apple-I-SRL-NO`. xtool does so from 1.27.0; an older one still works while its saved sign-in lasts.

**The helper servers** in `Anisette.servers` are down at times, each on its own, but they share their machines: an identity made on one works on all. So XLauncher takes the first that answers, and `xlauncher` does the same. A server set under **Advanced** is used alone. `mac-ani.jkcoxson.com` does not share them (-45061).

The password, the token and the anisette identity live in the Keychain (this device only). Apple keeps changing what it accepts from non-Apple clients, so the helper server, `X-MMe-Client-Info`, `User-Agent` and `Content-Type` can be changed under **Advanced** without a new build. `check/run.sh` tests the SRP math against a vector made separately in Python, and the request and answer handling; nothing on the PC talks to Apple.

## iOS cards

`Cards.swift` gives each open app its own XLauncher window, which iOS shows as a card. An iPhone app may not open a second window for itself: iOS takes that only from a trusted computer. So `xl_open_window` (`tools/control/src/ios.rs`) starts XLauncher through CoreDevice's app service, over the loopback VPN with the pairing file, like JIT. The cards do not use JIT itself.

- `__ForceNewScene` opens a new window. `__TargetSceneSessionPersistentIdentifier` brings one to the front, but only a window that is connected in the running process.
- **The window used last always wins.** A tap on XLauncher's icon and every link go there, and the app cannot tell an icon tap from a card tap. Checked on iOS 27.2: the scene update and its transition context are the same for both (`userLaunchEventTime` is that of the launch before), and `activationConditions` do not change which window the icon opens. So the way back is an edge swipe, **Show XLauncher** when holding the icon, or the **XLauncher** entry of the ready-made shortcuts as a Home Screen icon, which always opens XLauncher. Launching XLauncher through CoreDevice with its own window as `__TargetSceneSessionPersistentIdentifier` plus `__ActivateSuspended` shows nothing, but does not make that window the last used either.
- **An install makes iOS forget the ready-made shortcuts**, and their icons do nothing until XLauncher hands over its apps again. `Launcher.updateHomeIcons` does so at every start, also when an icon starts it in the background: the first tap after an install fails, the next one works.
- **XLauncher's own window is the connected one without an app.** Do not remember it by its session ID: an app can take that window over later.
- **After a cold start the first window always shows XLauncher**, unless a link or a new card started it (`Cards.appeared`). So a card tapped after iOS stopped XLauncher shows XLauncher too.
- **When iOS stops XLauncher, its cards stay in the switcher but are not loaded.** A new process cannot jump to them reliably, and only the card on the screen last comes back by itself. Opening XLauncher's own card anew would leave two, so `Cards.showLauncher` then shows XLauncher over the app in the current card (`covers`). An app whose old card is not loaded still gets a second one.
- Swiping a card away calls `sceneDidDisconnect` at once, but the session stays in `openSessions`, also when XLauncher was not running. So `Cards.recent` keeps its own list. UIKit refuses `requestSceneSessionDestruction` and `requestSceneSessionActivation` on an iPhone ("The current device does not support multiple scenes"), also with `supportsMultipleScenes` overridden.
- **The VPN check** (`XLHasLoopbackVPN`) listens on a port and calls it through 10.7.0.1. Only a VPN that loops back delivers that call, so another profile or VPN counts as off, and Mobile Data does not matter. iOS does not say which app runs the VPN. `Cards.open` checks only when it needs a new card, and `Launcher` then asks. An icon runs in the background, so its action fails with the same text instead.
- iOS calls every card XLauncher. `UIScene.title` and `subtitle` do not show on an iPhone (27.2), and no icon per window was found. Only an app installed on its own has its own card name and icon.

**Home Screen icons.** They are App Shortcuts: `HomeIcons` (`OpenAppIntent.swift`) lists every app under XLauncher in Shortcuts with its name and icon, and touching and holding one there offers **Add to Home Screen**. Settings only opens that page: no app can add an icon itself. With iOS cards the action runs in the background and brings up the app's own card. Otherwise it calls `continueInForeground` and opens the app inside XLauncher's one card. `alwaysConfirm: false` matters, or iOS asks on every tap. `Metadata.appintents` needs `supportedModes` 9 (background 1 + dynamic foreground 8), `ForegroundContinuable`, `autoShortcuts` and `autoShortcutProviderMangledName`. The Siri phrase files Xcode also makes are not needed for the icons. Do not go back to icons from a configuration profile (web clips): they open an empty web page first, which stays as a card, and iOS drops `TargetApplicationBundleIdentifier` from a profile that no company manages.

## Tweaks

LiveContainer loads every library in `Documents/Tweaks/<LCTweakFolder>` into an app, after CydiaSubstrate. `Sources/Tweaks.swift` fills that folder from a `.deb`: one folder for each package with its libraries and a `tweak.json`, named `PACKAGE.disabled` while it is off. The app's settings page and the PC use the same code.

```bash
cargo build --release --manifest-path tools/inject/Cargo.toml   # iosxinject: apps, tweaks, drop a .deb on it
Tweaks/build.sh MyTweak                                         # makes Tweaks/MyTweak.deb from the folder Tweaks/MyTweak
tools/inject/target/release/iosxinject install Tweaks/MyTweak.deb APP
```

- **`iosxinject`** runs `phone-control device state|apps|tweak` (`src/device.rs`). For a change that leaves `Documents/Debug/tweak-request.json`, starts XLauncher again and waits for `tweak-answer.json`: only XLauncher can sign. It needs Debug mode.
- **Did it load?** `Guest/Tweaks.m` writes `Library/XLauncher-tweaks.json` into the app's data folder, as the helper process cannot write to XLauncher's. With an error in it, or a new crash report instead, the tweak is turned off again. Logs of failures are in `~/.local/state/iosxinject/logs`.
- **Crashes.** When an app in the switcher stops with an error or a crash, `Sources/Crashes.swift` keeps the reason and the app's tweaks: Settings > Developer > Logs, the last 20.
- **Signing.** The library's signature must carry XLauncher's bundle ID as its identifier. With the file's own name iOS says "code signature invalid", although the certificate and all hashes are right.
- **Load commands.** Tweaks look for Substrate and their other libraries where a jailbreak has them. `MachO.prepared` rewrites those paths and keeps only the arm64 part. A library without room for that in its header, or with only arm64e, is refused.
- **zstd.** iOS cannot unpack it, so `iosxinject` repacks such a `.deb` first. In XLauncher itself it is refused.
- **Inside an app**, `CADisplayLink` never fires in the helper process, `UIUpdateLink` does. A tap recognizer on the window does not get touches on a button; a long press of 0 seconds does.

## Agent

A free account has no push notifications, so the PC brings them: `tools/agent serve` runs `phone-control device agent ask`, which copies a folder with `request.json` and pictures to `Library/XLauncher/agent/ID` and wakes XLauncher through CoreDevice's app service with `__ActivateSuspended`. XLauncher then runs in the background, posts a local notification and opens no card, whether it was stopped or suspended (iOS 27.2, over USB). The answer goes into the same folder as `answer.json`.

- **Only signed answers count.** The iPhone has two keys in its Secure Enclave: one for answers, and one for allowing something, which iOS uses only after Face ID or the passcode. The signature covers the hash of the exact request, a nonce and the time. The PC knows the public keys from `tools/agent pair`. Anything else counts as no answer, and the question stays open in the terminal.
- **Claude Code** shows its question in the terminal while a `PermissionRequest` hook waits, and the first answer wins. The iPhone rings after 8 seconds. Nothing tells the waiting hook that the terminal was faster, so the same command also listens to `PostToolUse`, `Stop`, `Interrupt` and others, and takes the request back.
- **Answers to AskUserQuestion** go into `updatedInput.answers`: question to label, several labels joined with a comma, or any typed text.
- **The page is a window of its own** over whatever the card shows, so a tapped notification needs no other card.
- **`didReceive` for notifications must finish on the main thread.** The async version does not, and UIKit stopped XLauncher for it.
- **Not yet:** without the cable. Files go through house_arrest, which needs USB here.

## Mobile Data

iOS's debug service refuses new connections from the loopback VPN while Mobile Data is on and Wi-Fi is not joined, so JIT and new cards fail there. Apps cannot switch Mobile Data. Since iOS 27 a notification can start a Shortcuts automation with nothing on the screen, so `JIT.swift` sends itself "Mobile Data off" and "Mobile Data on".

- **Off:** wait until `NWPathMonitor` no longer reports cellular. Connecting as soon as `pdp_ip0` lost its address failed about half the time.
- **On:** ask as soon as the debugger is attached (`attach_response` in its log). Waiting for it to finish takes much longer, because some apps never say that they have their JIT memory.
- **Make sure:** an automation can miss a notification, and iOS can pause XLauncher first. So it asks again until Mobile Data is back, and two notifications scheduled beforehand turn it on after 20 and 45 seconds even when XLauncher is gone.
- **A new ID for every notification.** The automation finds the title by looking the ID up in Spotlight's index. With one ID for both, it could still find "Mobile Data off" there and turn Mobile Data off again when asked for on.
- **Swiping the last card away stops XLauncher,** also while Mobile Data is off. `mobileDataOwed` remembers that, so the next start turns it on again.
- **What is left is iOS:** Spotlight holds the lookup until it has written the notification (`Stalling qid=` in searchd's log). That is usually well under a second, but took 9 to 12 seconds a few times on iOS 27.2. Asking again does not help, because it waits in the same line.

## Things that took a while to find out

- **Linking.** Swift for Linux brings its own `ld64.lld`, which cannot link for iOS. Pass `-use-ld=lld` together with `-Xclang-linker --ld-path=` pointing at the one in xtool's SDK. Both are needed.
- **`__isPlatformVersionAtLeast` undefined.** Link `libclang_rt.ios.a` from the SDK.
- **Frameworks "not found" while linking SwiftUI.** Add `System/Library/SubFrameworks` with `-Fsystem`.
- **"Unable to type-check in reasonable time"** in SwiftUI code that looks simple. Split the view, and wrap every toolbar button in a `ToolbarItem`.
- **App groups.** Free accounts get at most one, and Apple refused every name tried here. xtool also gives every part of the app its own keychain group. So XLauncher talks to its widget over a loopback connection.
- **`X-Apple-I-MD-M` not found.** The public server xtool uses for Apple sign-in data is down. See [xtool #525](https://github.com/xtool-org/xtool/issues/525). xtool 1.26.0 uses another one, and `XTL_OMNISETTE_URL` sets your own.
- **NSBundle in the helper process.** iOS refuses to run code from XLauncher's folder there. LiveContainer works around it for what an app links or `dlopen`s, not for `NSBundle load`, so Unity games quit at once. `Guest/Bundles.m` fixes that.
- **A helper process must call `exit`.** Returning from its entry point counts as a crash.
- **Screenshots over USB.** iOS answers only one per connection.
- **What is on the screen, without a picture.** `com.apple.accessibility.axAuditDaemon` answers `deviceFetchSpecialElement:` 0 with the first element on the screen, without moving the inspector's focus. The first 4 bytes of its value are the process ID, and on the Home Screen its identifier is the page's first icon. The same process ID, 8 zero bytes, a 1 and 7 zero bytes is the app itself. `_AXHierarchyElementsAttribute` gives the way down to an element and what is around it, so `tree` asks again at each end. No attribute we tried has a position, and `deviceFetchElementAtNormalizedDeviceCoordinate:` answers nothing.
- **Touches over USB** work only while the PC also receives the screen's video stream. iOS often misses the first touch of a connection when it is quick, so `tools/control` first rests a finger in the bottom right corner. iOS ignores swipes from the left edge.
- **Installs that hang at "Installing 100%".** iOS replaces an app only when none of its helper processes runs; otherwise the log says "plugins are busy" and it retries forever. An app playing music keeps its helper running. `renew.sh` first writes `Library/XLauncher/installing` into XLauncher's folder, which closes the apps (`InstallSignal.swift`, `Guest/Install.m`).
- **JIT in the switcher.** A helper process cannot start another helper, so the app cannot call the debugger itself there. XLauncher does (`JIT.attach`) once it knows the app's pid, and the app waits at start while `Library/XLauncher-jit` was in its data folder (`Guest/JIT.m`).
- **An app that dies when its music stops in the background (0xDEAD10CC).** iOS stops an app that it pauses while the app holds a lock on a file, such as an open database. Spotify died whenever a video in another app interrupted it, and so never played on. A file with the attribute `com.apple.runningboard.can-suspend-locked` is allowed. LiveContainer sets it only once an app has no background task left, so `Guest/Suspend.m` does it as soon as the app leaves the screen. The reports are `LiveProcess-*` with `RUNNINGBOARD 3735883980`.
- **Background audio** needs nothing extra: LiveContainer's Info.plist files already have `UIBackgroundModes` audio, and an app playing in a helper process keeps running while XLauncher is in the background or the iPhone is locked.
