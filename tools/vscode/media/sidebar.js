// The Device view: what the extension knows about the iPhone, and buttons for its commands.
const vscode = acquireVsCodeApi();
const icons = {
    play: '<path d="M5 3.5v9l8-4.5z"/>',
    screen: '<rect x="4.5" y="1.5" width="7" height="13" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.2"/><path d="M7 12.6h2" stroke="currentColor" stroke-width="1.2"/>',
    camera: '<path d="M2 5.5A1.5 1.5 0 0 1 3.5 4h1.6l1-1.5h3.8l1 1.5h1.6A1.5 1.5 0 0 1 14 5.5v6A1.5 1.5 0 0 1 12.5 13h-9A1.5 1.5 0 0 1 2 11.5z" fill="none" stroke="currentColor" stroke-width="1.2"/><circle cx="8" cy="8.5" r="2.3" fill="none" stroke="currentColor" stroke-width="1.2"/>',
    logs: '<path d="M3 4h10M3 7h10M3 10h7M3 13h5" stroke="currentColor" stroke-width="1.2" stroke-linecap="round"/>',
    bug: '<ellipse cx="8" cy="9" rx="3.5" ry="4.5" fill="none" stroke="currentColor" stroke-width="1.2"/><path d="M8 4.5v9M4.5 9H2m12 0h-2.5M5 6 3 4.5M11 6l2-1.5M5 12l-2 1.5M11 12l2 1.5" stroke="currentColor" stroke-width="1.2"/>',
    rocket: '<path d="M9.5 2.5c2 0 4 0 4 4l-4.5 4.5-3-3zM6 8 3.5 8.5 2.5 11l2.5-.5M8 10l-.5 2.5L5 13.5l.5-2.5" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linejoin="round"/>',
    bolt: '<path d="M9 1.5 4 9h3.5L7 14.5 12 7H8.5z"/>',
};
const icon = (name, cls = '') => `<svg class="icon ${cls}" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">${icons[name]}</svg>`;
const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);

function deviceCard(d, error) {
    if (!d) return `<section class="card device off">
        <div class="phone"><div class="notch"></div></div>
        <div><h2>No iPhone</h2><p class="muted">${esc(error && !/not connected/i.test(error) ? error : 'Connect it with a cable, unlock it and tap Trust.')}</p></div></section>`;
    const level = d.battery ?? 0;
    const check = (on, text, hint) => `<li class="${on ? 'on' : 'off'}" title="${esc(on ? '' : hint)}">${esc(text)}</li>`;
    return `<section class="card device">
        <div class="phone"><div class="notch"></div><div class="glow"></div></div>
        <div class="facts">
            <h2>${esc(d.name)}</h2>
            <p class="muted"><span class="dot"></span>Connected · iOS ${esc(d.ios)}</p>
            <div class="battery ${level <= 20 ? 'low' : ''}" title="Battery ${level}%"><div style="width:${level}%"></div></div>
            <p class="muted small">${level}%${d.charging ? ` ${icon('bolt', 'bolt')} charging` : ''}</p>
        </div>
        <ul class="checks">
            ${check(d.xlauncher, 'XLauncher', 'Install XLauncher first')}
            ${check(d.debug, 'Debug mode', 'XLauncher: Settings > Developer > Developer tools > Debug mode. Needed to install apps.')}
            ${check(d.developer, 'Developer', 'XLauncher: Settings > Developer. Needed for logs and the running app.')}
        </ul></section>`;
}

function render(s) {
    const project = s.project;
    const running = s.running.map(a => `<li><span class="dot live"></span><b>${esc(a.name)}</b>
        <span class="muted small">${a.usage?.memory != null ? `${Math.round(a.usage.memory)} MB` : ''}${a.usage?.cpu != null ? ` · ${Math.round(a.usage.cpu)}% CPU` : ''}</span></li>`).join('');
    const tool = (command, name, text) => `<button class="tool" data-command="${command}" ${s.device ? '' : 'disabled'}>${icon(name)}<span>${text}</span></button>`;
    document.body.innerHTML = `
        ${deviceCard(s.device, s.error)}
        <section class="card">
            <p class="label">App</p>
            ${project ? `<h3>${esc(project.name)}</h3><p class="muted small mono">${esc(project.bundle)}</p>`
                       : '<p class="muted">Open a folder with an xtool.yml.</p>'}
            <button class="run" data-command="xlauncher.run" ${project && s.device && !s.busy ? '' : 'disabled'}>
                ${s.busy ? '<span class="spinner"></span>' + esc(s.busy) + '…' : icon('play') + 'Run on iPhone'}</button>
            <label class="switch"><input type="checkbox" id="save" ${s.runOnSave ? 'checked' : ''}><span></span>Run again on save</label>
        </section>
        ${running ? `<section class="card"><p class="label">Running in XLauncher</p><ul class="running">${running}</ul></section>` : ''}
        <section class="tools">
            ${tool('xlauncher.screen', 'screen', 'Screen')}
            ${tool('xlauncher.screenshot', 'camera', 'Screenshot')}
            ${tool('xlauncher.logs', 'logs', 'Logs')}
            ${tool('xlauncher.crashReports', 'bug', 'Crash reports')}
            ${tool('xlauncher.openXLauncher', 'rocket', 'Open XLauncher')}
        </section>`;
}

document.addEventListener('click', e => {
    const button = e.target.closest('[data-command]');
    if (button && !button.disabled) vscode.postMessage({ type: 'command', command: button.dataset.command });
});
document.addEventListener('change', e => { if (e.target.id === 'save') vscode.postMessage({ type: 'runOnSave', on: e.target.checked }); });
window.addEventListener('message', e => render(e.data));
render(JSON.parse(decodeURIComponent(document.body.dataset.state)));
