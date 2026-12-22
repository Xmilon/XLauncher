# Live screen and touches

`tools/control serve` shows the iPhone's screen on the PC as live video and takes touches back, for the VS Code extension and for `tools/control/mirror.html`. It runs on Linux and Windows, needs only a USB cable, and works with any app on the iPhone.

```bash
tools/phone serve                  # or: tools/control/target/release/phone-control serve [--port 7310]
```

Then open http://127.0.0.1:7310/mirror.html in a browser to see and touch the iPhone.

## How fast

Measured on an iPhone 15 Pro Max with iOS 27.2, over USB 2:

| | |
|---|---|
| Video | H.264 High, 1296×2800, straight from the iPhone's encoder, never encoded again |
| Pictures | 45–47 a second, still or moving; the iPhone sends no more in this mode |
| Data | about 6 Mbit/s at most, the iPhone's limit |
| Touch to moving picture | 180–220 ms, measured from the touch leaving the PC to the first changed picture arriving, iOS's own reaction included |
| Viewer joins | first picture after about 40 ms |

## Protocol

Everything is on 127.0.0.1 only. Requests with an `Origin` header are refused unless it is `vscode-webview://…` or this server's own address, so web pages in a browser cannot touch the iPhone.

### `GET /`

```json
{"device": "iPhone", "model": "iPhone16,2", "width": 1296, "height": 2800, "scale": 0.9986,
 "orientation": "portrait", "codec": "avc1.640033", "format": "avcc"}
```

`device` is null while no iPhone is connected. `width` and `height` are the screen's part of the video: the decoded picture has a few more rows at the bottom, which are not the screen. `scale` is screen pixels per video pixel. `codec` is null until the first picture.

### `WS /screen`

Binary messages: 1 byte type, 8 bytes time (microseconds, big-endian, from when the server started), then the data.

| Type | Data |
|---|---|
| 1 | Decoder setup: an avcC record. Comes before the first key frame and again when it changes. |
| 2 | H.264 frame, not a key frame |
| 4 | H.264 key frame |
| 3 | JPEG: not used, the video always works |

Frames are AVCC: each NAL unit after its 4-byte big-endian length. A new viewer first gets the setup and then a key frame. With WebCodecs:

```js
decoder.configure({ codec: 'avc1.' + hex(data.slice(1, 4)), description: data, optimizeForLatency: true }); // type 1
decoder.decode(new EncodedVideoChunk({ type: type === 4 ? 'key' : 'delta', timestamp: time, data }));       // types 2 and 4
```

A viewer that falls behind gets nothing until the next key frame, which the server asks the iPhone for at once.

### `WS /input`

JSON text messages. `x` and `y` go from 0 0 (top left) to 1 1 (bottom right) of the screen part of the picture.

```json
{"t": "down", "x": 0.5, "y": 0.5}
{"t": "move", "x": 0.5, "y": 0.4}
{"t": "up", "x": 0.5, "y": 0.4}
{"t": "text", "s": "Hello"}
{"t": "key", "k": "home"}
```

Keys: `home`, `lock`, `volup`, `voldown`, and for typing `return`, `backspace`, `tab`, `esc`, `left`, `right`, `up`, `down`. Text goes through the iPhone's clipboard and is pasted, so any language works, and the clipboard keeps it. If the socket closes with a finger down, the finger is lifted.

### `GET /shot`

A PNG at the screen's full size, or 503 with a reason.

## Sharing the iPhone

`tools/phone` and `serve` take turns with the same lock (`~/.local/share/xlauncher-tools/phone.lock`):

- A `tools/phone` run stops every video stream when it ends. The picture freezes during the run, and `serve` starts it again right after, so viewers stay connected.
- Touches, text and keys from viewers are dropped while a `tools/phone` run holds the lock, so they cannot mix with an agent's sequence.
- When the iPhone is unplugged, `device` turns null and `serve` keeps looking for it every second.

## Windows

`tools/control` builds and runs natively on Windows. It reaches the iPhone through Apple's USB service on 127.0.0.1:27015, which comes with the Apple Devices app or iTunes, and that service also keeps the pairing (in `C:\ProgramData\Apple\Lockdown`). Install Rust, then:

```bat
cd tools\control
cargo build --release
target\release\phone-control.exe serve
```

The iPhone must trust the PC (tap Trust once) and have Developer Mode on. Touches also need Apple's developer image loaded once after every iPhone restart: `tools/phone image` does that on Linux; on Windows run `phone-control.exe image FOLDER` with the five files that `tools/phone` downloads into FOLDER.

What was checked: the Windows build (`cargo build --target x86_64-pc-windows-gnu`), and that same `.exe` running under Wine on Linux, talking to the iPhone through a TCP 27015 bridge to usbmuxd, the same way it talks to Apple's service on Windows: video at about 40 pictures a second and touches worked. It has not run on a real Windows PC yet.

If it does not work there, WSL works too: share the iPhone with WSL using [usbipd-win](https://github.com/dorssel/usbipd-win) (`usbipd bind` and `usbipd attach --wsl`), install `usbmuxd` in WSL and use the Linux steps. VS Code reaches `127.0.0.1:7310` in WSL by itself.
