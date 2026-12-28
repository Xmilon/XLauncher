<div align="center">

<img src="icon.png" width="120" alt="XLauncher icon">

# XLauncher

**Run as many of your own iPhone apps as you like, with a free Apple account.**

Install `.ipa` files, run them full screen, give emulators JIT. No jailbreak, no Mac.

<img src="docs/images/home.jpg" width="220" alt="XLauncher's app grid"> <img src="docs/images/settings.jpg" width="220" alt="App settings with permissions"> <img src="docs/images/jit.jpg" width="220" alt="JIT setup">

<img src="docs/images/gloom.jpg" width="500" alt="Gloom, a shooter that runs with JIT">

</div>

> [!TIP]
> **Not sure how to do this?** Let an AI coding agent do it with you, such as [Claude Code](https://claude.com/claude-code) or [opencode](https://opencode.ai) (free). Download this project (green **Code** button, then **Download ZIP**) and unzip it. Install the agent, open it in that folder and say: *"Install XLauncher on my iPhone"*. It reads [AGENTS.md](AGENTS.md) and guides you step by step.

## What it does

A free Apple account lets you have three apps of your own on an iPhone. XLauncher is one of them, and runs all the others inside itself.

- **Install** any `.ipa` with the + button. Update, back up and remove apps on the phone
- **Updates your apps**: pick a folder such as Downloads in Settings, and a newer `.ipa` of an app you have installs itself the next time you open XLauncher. The app keeps its data
- **Keep apps open** and switch between them in an overview. On iPhones with a Dynamic Island a small tab sits under it, on others a bar at the bottom. Or choose **Side swipe** in Settings to swipe in from the side, as on Android. Apps with JIT stay open too. Or choose **iOS cards** (experimental) in **Settings > Open apps**: each app then gets its own card in the iPhone's app switcher, like a real app, and a swipe from the left or right edge goes back to XLauncher. This needs the [JIT setup](#turn-on-jit-optional)
- **Dynamic Island**: when you leave XLauncher, a small Live Activity shows there. Other apps' activities, like Spotify's, stay visible
- **Music keeps playing** when music apps are in the background. Games pause, as they would on their own
- **Notifications** that apps make on the phone show under the app's name, and open the app when tapped
- **Claude can use your iPhone**: ask in the Claude app, and it taps, types and opens apps for you. Needs a computer that is on: see [Let Claude use your iPhone](#let-claude-use-your-iphone)
- **JIT** for emulators and games that support it, with the debugger built in. Switch it in the touch-and-hold menu
- **Unity games** such as Terraria
- **Permissions** for each app: camera, microphone, location, photos and more
- **Tweaks**: add `.deb` files that change how an app looks or works, in the app's settings (touch and hold it) or from a Linux computer with [iosxinject](docs/DEVELOPING.md#tweaks). Switch them off or remove them again there. A tweak can see everything the app can, so only add ones you trust. Ones that need a jailbreak do not work
- **Home Screen icons** that open your apps directly: **Settings > Home Screen icons**, three taps for each app. Also widgets with news from your apps, and reminders before your apps expire
- **Updates itself**: when a new version is out, the Apps page and a notification say so. It downloads, shows what's new and installs on the iPhone, no computer needed. This uses the JIT setup below; without it, update from the computer as when renewing
- **Renews itself**: it renews its 7 days on the iPhone when 2 days are left. The installer below hands it your sign-in, or sign in on the iPhone (in the **Updater**, or when XLauncher asks). Uses the JIT setup too; `xlauncher renew` on the computer always works

Tested on an iPhone 15 Pro Max with iOS 27.2. It needs iOS 26 or later.

## Install it (Linux or Windows, one line)

You need a cable and an Apple account. A second, unused Apple account is the careful choice. Connect the iPhone, unlock it, tap **Trust**, and run one line on the computer.

**Linux**, in a terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/Xmilon/XLauncher/main/install.sh | sh
```

**Windows**, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/Xmilon/XLauncher/main/install.ps1 | iex
```

It installs what is missing (on Linux `usbmuxd`, on Windows Apple's USB driver) and our own small program `xlauncher`. That asks for your Apple account, signs XLauncher and puts it on the iPhone. You need no iTunes, Impactor, xtool or anything else. Then, on the iPhone, only the first time:

1. Go to Settings > General > **VPN & Device Management**, tap your account and trust it.
2. Go to Settings > Privacy & Security > **Developer Mode**, turn it on and restart.
3. Open XLauncher. Your certificate and sign-in are already in it. Tap **+** and pick an `.ipa`.

After that:

| Command | What it does |
|---|---|
| `xlauncher update` | Installs the newest version of XLauncher and of this program. Your apps and their data stay |
| `xlauncher renew` | 7 more days for the version you have |
| `xlauncher login`, `logout` | Signs in with another Apple account, or forgets this one |
| `xlauncher certificate cert.p12` | Saves your certificate as a file, for other programs |

**Every 7 days** Apple's free signature runs out. XLauncher renews itself once JIT is set up; otherwise connect the iPhone and run `xlauncher renew` before that. Never delete XLauncher: that deletes the apps in it.

**What it keeps:** your password goes only to Apple and is not saved. The sign-in token and your signing key stay in `~/.local/share/xlauncher` or `%LOCALAPPDATA%\xlauncher`: do not share them. It never revokes a certificate.

**Used another tool before?** Coming from xtool, it goes on with that sign-in and key. Coming from Impactor or others, sign in with the same Apple account, so it replaces the XLauncher you have. When Apple has no room for one more certificate, it says so and stops.

> Tested on Linux with an iPhone 15 Pro Max. The Windows program was tested with the same iPhone through Wine, but `install.ps1` not yet on a real Windows PC, so tell us if something is different for you.

## Turn on JIT (optional)

Emulators for newer consoles need this to run fast. You set it up once.

1. **On the iPhone**, install [Clash Mi](https://apps.apple.com/app/clash-mi/id6744321968). In XLauncher, open **Settings > JIT** and tap **Add the loopback profile**. Select `loopback.yaml` in Clash Mi and turn it on. It only lets the phone talk to itself.
2. The installer already paired the iPhone with itself. Only if **Settings > JIT** says that the pairing file is missing, run `xlauncher renew` on the computer.
3. Tap **Test JIT**. It should say **JIT is ready**.
4. Touch and hold an app and turn on **Use JIT**. Known emulators, such as Manic EMU, Delta, PPSSPP and UTM, have it on already.
5. To see whether JIT works, turn on **Settings > Developer**, then **Developer tools > Show stats**: apps then show JIT status, frame rate and memory. **Last JIT log** shows what the debugger did.

After that, just have Clash Mi on when you open the app. iOS lets JIT connect on Wi-Fi, or with Mobile Data off: away from Wi-Fi, XLauncher turns Mobile Data off while the app opens and on again right after, with the **XLauncher JIT** shortcut. Add it once with **Add XLauncher JIT shortcut** in **Settings > JIT**.

iOS blocks JIT on mobile data, and apps can't switch Mobile Data themselves: only Settings, Control Center and Shortcuts can. This shortcut does just one thing: it turns Mobile Data off for a few seconds while a JIT app opens, then back on. It sends nothing anywhere, and you can look inside it or delete it in Shortcuts any time. Inside are two actions: **Set Mobile Data** set to **Shortcut Input** (off or on, as XLauncher asks), then **Nothing**, so it hands nothing back. To make it yourself instead, name a new shortcut **XLauncher JIT** and add those two actions.

**On iOS 27 this can happen without the Shortcuts app showing up**, for JIT and for iOS cards. XLauncher sends itself a hidden notification, and two automations react to it. **Settings > JIT > Away from Wi-Fi, without seeing it** lists the steps. A personal hotspot also stops for those few seconds.

## Let Claude use your iPhone

The Claude app cannot touch other apps by itself: iOS does not allow that. A Linux computer with this project and [Claude Code](https://claude.com/claude-code) can do it for it, over the cable or the same Wi-Fi. You need a Claude plan.

1. Set up `tools/phone`: run `./setup.sh`, then `tools/phone image` (again after every iPhone restart) and, for Wi-Fi, `tools/phone pair`, both with the cable.
2. On the computer, run `tools/claude-phone` and leave it open.
3. On the iPhone, open the Claude app, go to **Code** and choose the session **iPhone**. Ask for something, such as *"Turn on Dark Mode"*.

Claude gets only the iPhone's screen, not the computer's files. It sees everything on the screen, and is told to ask before it sends, buys or deletes something, but it can make mistakes: watch it, and press Ctrl+C on the computer to stop it. The iPhone has to stay unlocked.

## If something goes wrong

| Problem | Try this |
|---|---|
| "Untrusted Developer" | Trust your account: step 1 on the iPhone, above |
| XLauncher will not open after a week | `xlauncher renew`. Do not delete it: that deletes your apps' data |
| "Could not sign the app" | Run `xlauncher renew`: it hands XLauncher the certificate again. It changes if another tool makes a new one |
| JIT: "The loopback VPN is off" | Turn on Clash Mi with `loopback.yaml`. Away from Wi-Fi, set up **Settings > JIT > Away from Wi-Fi**, or turn off Mobile Data while the app opens |
| "Clash Mi is off" when you open an app | iOS cards need its VPN for each new card. Turn on Clash Mi with `loopback.yaml`, or tap **Open inside XLauncher**. If the VPN is on but another profile is selected, the message is the same |
| JIT stopped after an iOS update | Make a new pairing file with [idevice_pair](https://github.com/jkcoxson/idevice_pair/releases/latest) (**Remote pairing**, **Create**, **Save to file**), send it to the iPhone and import it in **Settings > JIT**. Never share it |
| An empty card opens before an app | The icon is from the **XLauncher icons** profile of an older version. Remove that profile in the Settings app under **General > VPN & Device Management**, then add the icons again in **Settings > Home Screen icons** |
| An installation hangs | Go to the Home Screen and pause music playing in XLauncher, then try again |

## Good to know

- **Only install apps you trust.** Apps inside XLauncher could read each other's data. Do not use it for banking.
- **iOS sees one app.** The app switcher shows one card, or with **iOS cards** one for each app, but iOS calls them all XLauncher. Notifications come from XLauncher, with the app's name in the title.
- **No push notifications.** Messages sent from a server need the app's own permission from Apple, and free accounts get none. Notifications an app sets itself, such as reminders and timers, work.
- **Widgets** are XLauncher's: add one, touch and hold it, then **Edit Widget** to choose the apps it shows. They show news only from apps made for XLauncher.
- **Automatic renewal keeps your Apple account on the iPhone**, in the Keychain, and talks only to Apple and to a helper server that makes the device data Apple asks for (anisette). That server sees the device data, never your password. You can choose another server or run your own in the Updater, or sign out to stop it.
- **iOS updates can break this**, JIT above all. Wait a few days before updating if you depend on it.
- Use it only with apps and games you are allowed to have.

## For developers

XLauncher comes with our own sample apps (Notes, Atlas, Gloom, Tune). They appear in a **Developer** section on the Apps page when **Settings > Developer** is on, next to the **Updater**, which also shows the days left.

On Linux, `./setup.sh` checks your tools, tells you how to install any that are missing, builds XLauncher and offers to install it. How it works and making apps for it: [docs/DEVELOPING.md](docs/DEVELOPING.md).

**Your iPhone as the test device in VS Code.** `setup.sh` also offers the XLauncher extension for VS Code (`tools/vscode`). Open an xtool app and press **Ctrl+F5**: it builds the app, installs it into XLauncher over the cable and opens it, in a few seconds. The **iPhone** view shows the phone and what runs, **iPhone Screen** shows the live screen and lets you tap and type with the mouse and keyboard, and the app's output streams into VS Code. It works on Linux and Windows; on Windows the build runs in WSL. Turn on **Settings > Developer** and **Debug mode** in XLauncher first. More in [tools/vscode/README.md](tools/vscode/README.md).

## Thanks

XLauncher is an interface and a set of additions around [LiveContainer](https://github.com/LiveContainer/LiveContainer), which does the hardest part. The computer's `xlauncher` signs with [isideload](https://github.com/nab138/isideload). JIT uses [StikJIT](https://github.com/StikDebug/StikJIT) and [idevice](https://github.com/jkcoxson/idevice). Built with [xtool](https://github.com/xtool-org/xtool).

Made by [Xmilon](https://github.com/Xmilon). Licensed under the [AGPL-3.0](LICENSE).
