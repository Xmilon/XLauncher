// The iPhone Screen panel: shows the screen server's video (docs/device-protocol.md) and sends touches, typing and buttons back.
const vscode = acquireVsCodeApi();
const { port, info } = JSON.parse(decodeURIComponent(document.body.dataset.state));
const SVG = p => `<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round">${p}</svg>`;
document.body.innerHTML = `
<header>
  <div class="title"><span class="dot"></span><b>${info.device ?? 'iPhone'}</b><span class="muted" id="stats"></span></div>
  <nav>
    <button data-key="home" title="Home">${SVG('<path d="M2.5 7.5 8 3l5.5 4.5M4 6.5V13h8V6.5"/>')}</button>
    <button data-key="lock" title="Lock">${SVG('<rect x="3.5" y="7" width="9" height="6.5" rx="1.5"/><path d="M5.5 7V5a2.5 2.5 0 0 1 5 0v2"/>')}</button>
    <button data-key="voldown" title="Volume down">${SVG('<path d="M2.5 6h2l3-2.5v9l-3-2.5h-2zM10.5 8h3"/>')}</button>
    <button data-key="volup" title="Volume up">${SVG('<path d="M2.5 6h2l3-2.5v9l-3-2.5h-2zM10.5 8h3M12 6.5v3"/>')}</button>
    <span class="sep"></span>
    <button id="zoom" title="Pixel-perfect size">${SVG('<path d="M2.5 5.5v-3h3M13.5 5.5v-3h-3M2.5 10.5v3h3M13.5 10.5v3h-3"/>')}<span>Fit</span></button>
    <button id="shot" title="Screenshot">${SVG('<path d="M2 5.5A1.5 1.5 0 0 1 3.5 4h1.6l1-1.5h3.8l1 1.5h1.6A1.5 1.5 0 0 1 14 5.5v6a1.5 1.5 0 0 1-1.5 1.5h-9A1.5 1.5 0 0 1 2 11.5z"/><circle cx="8" cy="8.5" r="2.3"/>')}</button>
  </nav>
</header>
<main id="stage"><div id="frame"><canvas id="screen" tabindex="0" aria-label="iPhone screen. Click to touch, type to enter text."></canvas></div><div id="overlay">Connecting…</div></main>
<footer class="muted">Click and drag to touch. Click the screen, then type. Paste with Ctrl+V.</footer>`;

const canvas = document.getElementById('screen'), context = canvas.getContext('2d'), overlay = document.getElementById('overlay');
const stage = document.getElementById('stage'), zoom = document.getElementById('zoom'), stats = document.getElementById('stats');
let pixelPerfect = false, latest = null, frames = 0;

// Layout: fit the stage, or one iPhone pixel per screen pixel (scrolls when bigger).
let size = [info.width || 1179, info.height || 2556];
function layout() {
    const [w, h] = size;
    const scale = pixelPerfect ? 1 / devicePixelRatio : Math.min((stage.clientWidth - 32) / w, (stage.clientHeight - 32) / h);
    canvas.style.width = `${Math.round(w * scale)}px`;
    canvas.style.height = `${Math.round(h * scale)}px`;
    stage.classList.toggle('scroll', pixelPerfect);
}
new ResizeObserver(layout).observe(stage);
zoom.onclick = () => { pixelPerfect = !pixelPerfect; zoom.querySelector('span').textContent = pixelPerfect ? '1:1' : 'Fit'; zoom.classList.toggle('on', pixelPerfect); layout(); };
document.getElementById('shot').onclick = () => vscode.postMessage({ type: 'shot' });

function show(picture) {
    // The decoded picture has a few rows below the screen: show only info's width and height.
    const w = Math.min(info.width || picture.displayWidth, picture.displayWidth), h = Math.min(info.height || picture.displayHeight, picture.displayHeight);
    if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; size = [w, h]; layout(); }
    if (!latest) requestAnimationFrame(draw);
    else latest.close();
    latest = picture;
}
function draw() {
    if (!latest) return;
    context.drawImage(latest, 0, 0, canvas.width, canvas.height, 0, 0, canvas.width, canvas.height);
    latest.close();
    latest = null;
    frames++;
}
setInterval(() => { stats.textContent = canvas.width ? `${canvas.width}×${canvas.height} · ${frames} fps` : ''; frames = 0; }, 1000);

// H.264 in AVCC: type 1 is the avcC record, 4 a key frame, 2 any other frame.
let decoder = null, waitForKey = true;
const hex = b => b.toString(16).padStart(2, '0');
function configure(avcC) {
    if (decoder && decoder.state !== 'closed') decoder.close();
    decoder = new VideoDecoder({ output: show, error: e => { overlay.textContent = `Video error: ${e.message}`; overlay.hidden = false; waitForKey = true; } });
    decoder.configure({ codec: 'avc1.' + [...avcC.subarray(1, 4)].map(hex).join(''), description: avcC, optimizeForLatency: true });
    waitForKey = true;
}
function decode(data, key, timestamp) {
    if (decoder?.state !== 'configured' || waitForKey && !key) return;
    waitForKey = false;
    decoder.decode(new EncodedVideoChunk({ type: key ? 'key' : 'delta', timestamp, data }));
}

function connect(route, onOpen, onMessage) {
    const socket = new WebSocket(`ws://127.0.0.1:${port}${route}`);
    socket.binaryType = 'arraybuffer';
    socket.onopen = () => onOpen?.(socket);
    socket.onmessage = onMessage;
    socket.onclose = () => { overlay.textContent = 'Reconnecting…'; overlay.hidden = false; setTimeout(() => connect(route, onOpen, onMessage), 1000); };
    return socket;
}
connect('/screen', () => { overlay.hidden = true; }, e => {
    const message = new Uint8Array(e.data), payload = message.subarray(9);
    const time = Number(new DataView(e.data).getBigUint64(1));
    if (message[0] === 1) configure(payload.slice());
    else if (message[0] === 2 || message[0] === 4) decode(payload, message[0] === 4, time);
});

let input = null, typed = '', typing = null;
connect('/input', s => input = s);
const deliver = message => input?.readyState === 1 && input.send(JSON.stringify(message));
// Text is pasted on the iPhone, so letters typed quickly go together; anything else sends them first, in order.
function send(message) {
    if (message.t === 'text') { typed += message.s; clearTimeout(typing); typing = setTimeout(() => send({}), 120); return; }
    if (typed) { deliver({ t: 'text', s: typed }); typed = ''; }
    if (message.t) deliver(message);
}
document.querySelectorAll('[data-key]').forEach(b => b.onclick = () => send({ t: 'key', k: b.dataset.key }));

// Touch: positions from 0 to 1 over the picture as shown.
const at = e => { const r = canvas.getBoundingClientRect(); return { x: Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)), y: Math.min(1, Math.max(0, (e.clientY - r.top) / r.height)) }; };
canvas.addEventListener('pointerdown', e => { if (e.button) return; canvas.setPointerCapture(e.pointerId); canvas.focus(); send({ t: 'down', ...at(e) }); });
canvas.addEventListener('pointermove', e => { if (canvas.hasPointerCapture(e.pointerId)) send({ t: 'move', ...at(e) }); });
canvas.addEventListener('pointerup', e => { if (canvas.hasPointerCapture(e.pointerId)) send({ t: 'up', ...at(e) }); });
canvas.addEventListener('pointercancel', e => send({ t: 'up', ...at(e) }));

// Typing: characters as text, the keys that edit or move as keys.
const keys = { Enter: 'return', Backspace: 'backspace', Tab: 'tab', Escape: 'esc', ArrowLeft: 'left', ArrowRight: 'right', ArrowUp: 'up', ArrowDown: 'down' };
canvas.addEventListener('keydown', e => {
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    if (keys[e.key]) send({ t: 'key', k: keys[e.key] });
    else if (e.key.length === 1) send({ t: 'text', s: e.key });
    else return;
    e.preventDefault();
});
document.addEventListener('paste', e => { const s = e.clipboardData.getData('text'); if (s) send({ t: 'text', s }); });
layout();
