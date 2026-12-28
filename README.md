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
- **Renews itself**: sign in once with your Apple account (in the **Updater**, or when XLauncher asks), and it renews its 7 days on the iPhone when 2 days are left. Uses the JIT setup too; renewing from the computer still works. Developers who use xtool can skip the password: `tools/phone signin` hands XLauncher the PC's sign-in instead

Tested on an iPhone 15 Pro Max with iOS 27.2. It needs iOS 26 or later.

## Install it (Linux, one line)

You need a cable and an Apple account. A second, unused Apple account is the careful choice. Connect the iPhone, unlock it, tap **Trust**, and run:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Xmilon/XLauncher/main/tools/xlauncher)" xlauncher install
```

It says what is missing on your computer, downloads [xtool](https://github.com/xtool-org/xtool) and XLauncher's newest release, asks for your Apple account and installs. Then it lists the few steps on the iPhone. After that:

| Command | What it does |
|---|---|
| `xlauncher update` | Installs the newest version. Your apps and their data stay |
| `xlauncher renew` | 7 more days for the version you have |
| `xlauncher certificate cert.p12` | Makes the file for **Import certificate** |

It never revokes a certificate. Go on using the tool you installed with: another one signs XLauncher under another name, which makes a second, empty XLauncher.

## Install it (Windows or Linux, with Impactor)

You need a cable, about 15 minutes, and an Apple account. A second, unused Apple account is the careful choice.

1. **On the computer**, install [Impactor](https://github.com/claration/Impactor/releases/latest). On Windows, also install [iTunes](https://support.apple.com/en-us/106372) from Apple. On Linux, also install `usbmuxd`.
2. Download `XLauncher.ipa` from this project's [releases](../../releases).
3. Connect the iPhone, unlock it and tap **Trust**.
4. In Impactor, sign in with your Apple account, drop `XLauncher.ipa` onto it and click **Install**.
5. **On the iPhone**, go to Settings > General > **VPN & Device Management**, tap your account and trust it.
6. Go to Settings > Privacy & Security > **Developer Mode**, turn it on and restart.
7. In Impactor, use **Export P12**. Send that file to the iPhone, then choose it in XLauncher under **Import certificate** and leave the password empty. Delete the file afterwards: it contains your private key.

Now tap **+** in XLauncher and pick an `.ipa`.

> These steps follow Impactor's and LiveContainer's own guides. XLauncher itself has only been installed with xtool on Linux so far, so tell us if a step is different for you.

**Every 7 days** Apple's free signature runs out. Connect the iPhone and repeat step 4 before that. Your apps and their data stay. XLauncher can remind you.

## Turn on JIT (optional)

Emulators for newer consoles need this to run fast. You set it up once.

1. **On the iPhone**, install [Clash Mi](https://apps.apple.com/app/clash-mi/id6744321968). In XLauncher, open **Settings > JIT** and tap **Add the loopback profile**. Select `loopback.yaml` in Clash Mi and turn it on. It only lets the phone talk to itself.
2. **On the computer**, open [idevice_pair](https://github.com/jkcoxson/idevice_pair/releases/latest) with the iPhone connected. Choose **Remote pairing**, click **Create**, then **Save to file**.
3. Send that file to the iPhone and import it in **Settings > JIT**. Never share it.
4. Tap **Test JIT**. It should say **JIT is ready**.
5. Touch and hold an app and turn on **Use JIT**. Known emulators, such as Manic EMU, Delta, PPSSPP and UTM, have it on already.
6. To see whether JIT works, turn on **Settings > Developer**, then **Developer tools > Show stats**: apps then show JIT status, frame rate and memory. **Last JIT log** shows what the debugger did.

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
| "Untrusted Developer" | Step 5 above |
| XLauncher will not open after a week | Install it again, step 4. Do not delete it: that deletes your apps' data |
| "Could not sign the app" | Import the certificate again. It changes if another tool makes a new one |
| JIT: "The loopback VPN is off" | Turn on Clash Mi with `loopback.yaml`. Away from Wi-Fi, set up **Settings > JIT > Away from Wi-Fi**, or turn off Mobile Data while the app opens |
| "Clash Mi is off" when you open an app | iOS cards need its VPN for each new card. Turn on Clash Mi with `loopback.yaml`, or tap **Open inside XLauncher**. If the VPN is on but another profile is selected, the message is the same |
| JIT stopped after an iOS update | Make and import a new pairing file |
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

XLauncher is an interface and a set of additions around [LiveContainer](https://github.com/LiveContainer/LiveContainer), which does the hardest part. JIT uses [StikJIT](https://github.com/StikDebug/StikJIT) and [idevice](https://github.com/jkcoxson/idevice). Built with [xtool](https://github.com/xtool-org/xtool).

Made by [Xmilon](https://github.com/Xmilon). Licensed under the [AGPL-3.0](LICENSE).
