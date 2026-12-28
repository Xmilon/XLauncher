# For AI agents

You are helping someone install, use or develop XLauncher: an iPhone app that runs other `.ipa` apps inside itself, on top of [LiveContainer](https://github.com/LiveContainer/LiveContainer). Most users are not developers. Do the work for them where you can, explain each step in plain words, and keep to these rules.

## Rules

- **Never revoke a certificate** without asking. A free account has few, and revoking one breaks apps signed with it. Run `xtool install` with `</dev/null`, so it can never answer yes to a revoke prompt.
- **Never delete XLauncher from the iPhone.** That deletes every app inside and all their data. To fix it, install it again over the old one.
- **Never commit** `tools/local.env`, `.p12` files, pairing files, certificates, the iPhone's UDID or the Apple team ID. Do not paste them into chats, issues or logs either.
- **Ask before using another app slot.** A free account has three apps on the phone, and XLauncher is one.
- Only install apps the user gave you or asked for.

## Install for a user (Windows or Linux)

On Linux, `tools/xlauncher install` does the computer's part; the user types their Apple account into it themselves. Test it with `bash check/xlauncher.sh`. On Windows, follow "Install it" in [README.md](README.md). The user does the clicks in [Impactor](https://github.com/claration/Impactor/releases/latest) and on the iPhone; you tell them what to click and check what you can. On Linux, `idevice_id -l` shows whether the iPhone is connected and trusted.

## Install as a developer (Linux)

```bash
./setup.sh          # checks tools, fetches a library, writes tools/local.env, builds, offers to install
```

It stops and says what to install when a tool is missing. `xtool setup` needs the user: it asks for their Apple account and for Xcode.xip from Apple. Windows works only through WSL, untested.

After the first install, the user imports the signing certificate in XLauncher: `tools/export-certificate cert.p12`, send it to the phone, import it under **Import certificate**, then delete the file.

## Build and test

```bash
./build.sh                                     # makes XLauncher.ipa
bash check/run.sh                              # tests that run on the PC
xtool install --usb XLauncher.ipa </dev/null   # the iPhone must be on the Home Screen, or it can hang
```

On Linux, SourceKit errors like "No such module UIKit" are noise: only `./build.sh` counts.

## Control the iPhone

`tools/phone` taps, swipes, types and takes screenshots over USB. Run it without arguments for every command. It needs `tools/local.env`, Rust the first time, `tools/phone image` once after every iPhone restart, and Debug mode in XLauncher (Settings > Developer, then Developer tools) for `install` and `log`.

It holds a lock, so several agents can use it, but another may change the screen between your calls. Put a whole check in one call and start from a known state:

```bash
tools/phone do "open" "tap Settings" "until Running apps" "see"
```

`see` prints every text on the screen with its position, and `tap TEXT`, `hold TEXT` and `until TEXT` find it themselves (with `tesseract`). That is faster than looking at pictures; use `shot` for how something looks. A missing text stops the rest of the run, so nothing gets tapped on the wrong screen: check with `until` that XLauncher is in front before you tap positions.

`where` says in one line which app is in front (also one inside XLauncher) or which Home Screen page shows. `home` goes to the page that showed last, and to the first one only when pressed again there, so check before you tap positions. For up to 3 seconds after `home` iOS still names the app before, so `wait 3` first. `tree` prints every label, button and state (such as "Selected") of the app in front, exactly as iOS has them; it has no positions and lists what is scrolled away or covered too, so do not take it as proof that something can be tapped.

Screenshots and `tree` can show private things. Only keep shots of XLauncher and the apps in it. Ask the user to turn Debug mode off when you are done.

## Claude on the iPhone

`tools/claude-phone` starts Claude Code with Remote Control and only the iPhone's screen as tools (`tools/phone-mcp`, an MCP server over `tools/phone do`). Without the cable `tools/phone` finds the iPhone over Wi-Fi with the pairing file from `tools/phone pair`; copying files (`install`, `log`) still needs the cable. Test it with `python3 check/phone_mcp.py`, and for real with `tools/claude-phone -p "What is on the screen?"`.

## Ask the user on the iPhone

`tools/agent` sends questions and permission requests from agents on the PC to XLauncher's **Agent** (Developer section), over the cable. `tools/agent install` makes it a systemd user service, `tools/agent pair` connects the iPhone once Agent is on; the user compares the code. Claude Code uses it through hooks, other agents through `tools/agent mcp` (`ask`, `notify`). Never approve a permission for the user there: that is what Face ID is for. Test it with `python3 check/agent.py`; how it works is in [Agent](docs/DEVELOPING.md#agent).

## Phone control without a computer

Settings > Phone control starts the same control inside XLauncher: `Control/XLControl.swift` and `tools/control/src/ios.rs` become `XLControl.dylib`, which reaches iOS through the loopback VPN like JIT. It serves the tools of `tools/control/src/tools.json` over MCP on 127.0.0.1:7311, only with the token from the setup command. It plays silence to stay awake, which blocks installs: `InstallSignal` turns it off first. Test the logic with `cargo test --release` in `tools/control`.

## VS Code extension

`tools/vscode` is a local extension (`npm run package` makes `xlauncher-device.vsix`, `setup.sh` offers to install it). It runs everything through `tools/control`'s program: `phone-control device info|apps|install|logs|crashes` (`src/device.rs`) and `phone-control serve` for the screen ([docs/device-protocol.md](docs/device-protocol.md)). `device install` copies the `.ipa` into XLauncher's `Documents/Debug` with an `open` file next to it and starts XLauncher again; XLauncher installs it and opens it (`Launcher.activate`). Without `XL_UDID` and `XL_APP` it uses the one iPhone on USB and the installed app whose ID ends in `.com.example.XLauncher`. Test its logic with `node --test tools/vscode/test/`.

## Tweaks

`iosxinject` (`tools/inject`) puts `.deb` tweaks into apps: `iosxinject list`, `install FILE.deb APP`, `on`, `off` and `remove APP PACKAGE`, `log`. Every change starts XLauncher again, which closes all open apps, so ask first when the user is using the iPhone. `Tweaks/build.sh NAME` builds one from a folder in `Tweaks/`. Read [Tweaks](docs/DEVELOPING.md#tweaks) before changing how they are signed or loaded.

## Developer switch

Settings > Developer shows **Developer tools**: Debug mode, a stats box over every app (FPS, memory, CPU, threads, JIT), Monitor (CPU, memory, battery, network and the open apps, live), Debug info with **Copy all** for bug reports, Logs (XLauncher's own and each app's stdout/stderr), Test apps, Restart and a crash test. Off, XLauncher looks and works as for everyone. `tools/phone memory` only has numbers while it is on.

## Crash reports

```bash
idevicecrashreport -k -e /tmp/crashes    # -k keeps them on the phone; keep them out of git
```

XLauncher's own crashes are named `LiveContainer-*`. Apps inside run in a helper process, `LiveProcess-*`. `tools/phone log` shows the last JIT debugger log.

## Pitfalls

The full list is in [docs/DEVELOPING.md](docs/DEVELOPING.md#things-that-took-a-while-to-find-out). The ones that cost the most time:

- A helper process must call `exit`. Returning from its entry point counts as a crash.
- iOS answers one screenshot per USB connection, and touches work only while the screen's video stream runs. `tools/phone` handles both.
- Installing with `Sources/OpenAppIntent.swift` changed: keep `Sources/Metadata.appintents` in step, or Shortcuts loses the action.
- Home Screen icons are App Shortcuts, never web clips from a profile, and links go to the window used last. Read [iOS cards and Mobile Data](docs/DEVELOPING.md#ios-cards) before changing either.
- An install hangs while XLauncher is open or one of its apps still runs, such as music in the background. Go to the Home Screen, check that it really left, and pause the music first. `tools/renew/renew.sh` closes the apps itself.
- Free accounts get no usable app group, so XLauncher talks to its widget over a loopback connection.
- Every 7 days the signature runs out. Install again; never delete.
