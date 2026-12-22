# XLauncher: iPhone as test device

Build iPhone apps on Linux or Windows, without a Mac, and test them on your own iPhone inside XLauncher.

- **Run on iPhone** (Ctrl+F5, the ▶ in the status bar or the editor title): builds the xtool project with `xtool dev build --ipa`, installs it into XLauncher over the cable and opens it. Build errors show in Problems. Turn on **Run again on save** to do this on every save.
- **iPhone view** in the activity bar: the iPhone, its battery, what runs in XLauncher, and buttons for everything below.
- **iPhone Screen**: the live screen. Click and drag to touch, type to enter text, buttons for Home, Lock and volume, a screenshot button, and Fit or pixel-perfect size.
- **iPhone App** output: what the app prints, live. `File.swift:12` opens the code.
- **Screenshots** go to Pictures/iPhone. **Crash reports** of XLauncher and its apps open in the editor.

## What the iPhone needs

XLauncher installed, with **Settings > Developer** on, and **Debug mode** on under Developer tools. VS Code asks when Debug mode is off. The screen also needs Apple's developer image, which the extension loads itself once after every restart of the iPhone.

## Windows

xtool and the iOS SDK live in WSL, so the build runs there (`wsl xtool dev build --ipa`, set up as in docs/DEVELOPING.md). The iPhone is reached directly from Windows: install [iTunes](https://support.apple.com/en-us/106372) from Apple for its USB driver, and package this extension on Windows so it carries the Windows program.

## Build it

```bash
cd tools/vscode
npm install
npm run package                                  # makes xlauncher-device.vsix, with tools/control built in
code --install-extension xlauncher-device.vsix
```
