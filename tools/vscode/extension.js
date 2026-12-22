// The iPhone with XLauncher as the test device: build, install, open, watch the screen and the logs.
const vscode = require('vscode');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
const device = require('./device');

let context, output, logChannel, diagnostics, sidebar, screen;
let state = { device: null, error: null, project: null, running: [], busy: null, runOnSave: false };
let logProcess = null, serverProcess = null, polling = false, runAgain = false;

const config = () => vscode.workspace.getConfiguration('xlauncher');
const program = () => device.control(context.extensionPath, config().get('control'));
const port = () => config().get('screenPort');

function update(change) {
    Object.assign(state, change);
    sidebar?.webview.postMessage(state);
    const d = state.device;
    deviceItem.text = d ? `$(device-mobile) ${d.battery ?? '?'}%${d.charging ? ' $(zap)' : ''}` : '$(device-mobile) $(circle-slash)';
    deviceItem.tooltip = d ? `${d.name}, iOS ${d.ios}` : state.error || 'No iPhone connected';
    runItem.text = state.busy ? `$(loading~spin) ${state.busy}` : '$(play) Run on iPhone';
}
let deviceItem, runItem;

async function poll() {
    if (polling || !vscode.window.state.focused) return;
    polling = true;
    try {
        const info = await device.info(program());
        const running = sidebar?.visible && info.developer ? (await device.apps(program())).filter(a => a.running) : state.running;
        update({ device: info, running, error: null });
    } catch (e) { update({ device: null, running: [], error: e.message }); } finally { polling = false; }
}

/** The xtool project of the file being edited, or the first one in the workspace. */
async function findProject() {
    let dir = vscode.window.activeTextEditor?.document.uri.fsPath;
    while (dir && dir !== path.dirname(dir)) {
        dir = path.dirname(dir);
        const found = device.project(dir);
        if (found) return found;
    }
    const [yml] = await vscode.workspace.findFiles('**/xtool.yml', '**/{.build,xtool,node_modules}/**', 1);
    return yml ? device.project(path.dirname(yml.fsPath)) : null;
}

function showProject(project) {
    if (!project) return;
    vscode.commands.executeCommand('setContext', 'xlauncher.hasProject', true);
    update({ project });
}

/** Waits until XLauncher's Debug mode is on, asking the user. False when they give up. */
async function debugMode() {
    for (;;) {
        const info = await device.info(program());
        update({ device: info });
        if (!info.xlauncher) throw new Error('XLauncher is not on this iPhone. Install it first, as the README says.');
        if (info.debug) return true;
        const choice = await vscode.window.showWarningMessage('Turn on Debug mode in XLauncher, so VS Code can install apps: Settings > Developer > Developer tools > Debug mode.',
            { modal: true }, 'Open XLauncher', 'I turned it on');
        if (!choice) return false;
        if (choice === 'Open XLauncher') await device.openXLauncher(program()).catch(() => {});
    }
}

async function runOnIPhone() {
    if (state.busy) { runAgain = true; return; }
    const project = await findProject();
    if (!project) return vscode.window.showErrorMessage('No app here: open a folder with an xtool.yml (make one with xtool new).');
    update({ project });
    try {
        await vscode.window.withProgress({ location: vscode.ProgressLocation.Notification, title: project.name }, async progress => {
            update({ busy: 'Building' });
            progress.report({ message: 'Building…' });
            output.clear();
            let text = '';
            const ipa = await device.build(project.folder, config().get('xtool'), t => { text += t; output.append(t); })
                .finally(() => showProblems(text))
                .catch(e => { output.show(true); throw e; });
            update({ busy: 'Installing' });
            progress.report({ message: 'Installing on the iPhone…' });
            if (!(await debugMode())) return;
            await device.install(program(), ipa);
            update({ busy: 'Opening' });
            progress.report({ message: 'Opening in XLauncher…' });
            followLogs(project);
            if (state.device?.developer && await opened(project.bundle)) vscode.window.setStatusBarMessage(`$(check) ${project.name} runs on the iPhone`, 5000);
        });
    } catch (e) {
        vscode.window.showErrorMessage(e.message, 'Show output').then(c => c && output.show());
    } finally {
        update({ busy: null });
        if (runAgain) { runAgain = false; runOnIPhone(); }
    }
}

/** Waits up to 40 seconds for the app to report that it runs (Guest/Memory.m, Developer on). */
async function opened(bundle) {
    for (let i = 0; i < 20; i++) {
        const running = (await device.apps(program()).catch(() => [])).filter(a => a.running);
        update({ running });
        if (running.some(a => a.bundle === bundle)) return true;
        await new Promise(r => setTimeout(r, 2000));
    }
    return false;
}

function showProblems(text) {
    diagnostics.clear();
    const byFile = new Map();
    for (const p of device.problems(text)) {
        const range = new vscode.Range(p.line - 1, p.column - 1, p.line - 1, p.column - 1);
        const severity = { error: 0, warning: 1, note: 2 }[p.severity];
        byFile.set(p.file, [...(byFile.get(p.file) || []), new vscode.Diagnostic(range, p.message, severity)]);
    }
    for (const [file, list] of byFile) diagnostics.set(vscode.Uri.file(file), list);
}

function followLogs(project) {
    logProcess?.kill();
    logChannel.clear();
    if (!state.device?.developer) logChannel.appendLine('Turn on Settings > Developer in XLauncher to see what the app prints here.');
    else logProcess = device.logs(program(), project.bundle, t => logChannel.append(t));
    logChannel.show(true);
}

/** file:line in the logs opens the code: absolute paths as they are, others by their end in the workspace. */
const links = {
    provideDocumentLinks(document) {
        if (!document.uri.path.includes('iPhone App')) return []; // only the app's own output channel
        const found = [];
        for (let i = 0; i < document.lineCount; i++)
            for (const l of device.sourceLinks(document.lineAt(i).text)) {
                const link = new vscode.DocumentLink(new vscode.Range(i, l.start, i, l.start + l.length));
                link.data = l;
                found.push(link);
            }
        return found;
    },
    async resolveDocumentLink(link) {
        const { file, line, column } = link.data;
        let uri = path.isAbsolute(file) && fs.existsSync(file) ? vscode.Uri.file(file) : null;
        if (!uri) {
            const end = file.replace(/\\/g, '/').split('/').slice(-2).join('/');
            const matches = await vscode.workspace.findFiles(`**/${path.basename(file)}`, '**/{.build,xtool}/**', 20);
            uri = matches.find(m => m.path.endsWith('/' + end)) || matches[0];
        }
        if (uri) link.target = uri.with({ fragment: `L${line},${column}` });
        return link;
    },
};

async function screenshot() {
    const folder = config().get('screenshotFolder') || path.join(os.homedir(), 'Pictures', 'iPhone');
    fs.mkdirSync(folder, { recursive: true });
    const file = path.join(folder, `iPhone ${new Date().toISOString().slice(0, 19).replace(/:/g, '-').replace('T', ' ')}.png`);
    await vscode.window.withProgress({ location: vscode.ProgressLocation.Window, title: 'Taking a screenshot' }, async () => {
        const png = await device.get(port(), '/shot', true);
        if (png) fs.writeFileSync(file, png);
        else { await developerImage(); await device.shot(program(), file); }
    });
    vscode.commands.executeCommand('vscode.open', vscode.Uri.file(file), { viewColumn: vscode.ViewColumn.Beside, preview: true });
}

const developerImage = () => device.developerImage(program(), path.join(context.globalStorageUri.fsPath, 'developer-image'));

async function crashReports() {
    const folder = path.join(context.globalStorageUri.fsPath, 'crashes');
    const found = await vscode.window.withProgress({ location: vscode.ProgressLocation.Notification, title: 'Copying crash reports…' }, () => device.crashes(program(), folder));
    if (!found.length) return vscode.window.showInformationMessage('No new crash reports from XLauncher or its apps.');
    const newest = found.sort((a, b) => fs.statSync(b).mtimeMs - fs.statSync(a).mtimeMs)[0];
    vscode.commands.executeCommand('vscode.open', vscode.Uri.file(newest));
    const choice = await vscode.window.showInformationMessage(`${found.length} new crash report${found.length > 1 ? 's' : ''}. The newest is open.`, 'Show all');
    if (choice) vscode.commands.executeCommand('revealFileInOS', vscode.Uri.file(newest));
}

/** The screen server from tools/control (docs/device-protocol.md): uses one that runs, or starts it. */
async function screenServer() {
    let info = await device.get(port(), '/');
    if (info) return info;
    await developerImage();
    serverProcess = spawn(program(), ['serve', '--port', String(port())], { windowsHide: true });
    let errors = '';
    serverProcess.stderr.on('data', d => errors += d);
    serverProcess.on('close', () => serverProcess = null);
    for (let i = 0; i < 30 && serverProcess && !info; i++) {
        await new Promise(r => setTimeout(r, 500));
        info = await device.get(port(), '/');
    }
    if (!info) throw new Error(`The screen did not start. ${errors.trim().split('\n').pop() || ''}`);
    return info;
}

function media(webview, name) { return webview.asWebviewUri(vscode.Uri.joinPath(context.extensionUri, 'media', name)); }
const nonce = () => [...Array(24)].map(() => Math.random().toString(36)[2]).join('');

function page(webview, title, script, style, extraCSP, data) {
    const n = nonce();
    return `<!DOCTYPE html><html lang="en"><head><meta charset="UTF-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src ${webview.cspSource} blob: data:; style-src ${webview.cspSource}; script-src 'nonce-${n}'; ${extraCSP}">
<meta name="viewport" content="width=device-width, initial-scale=1"><link rel="stylesheet" href="${media(webview, style)}"><title>${title}</title></head>
<body data-state="${encodeURIComponent(JSON.stringify(data))}"><script nonce="${n}" src="${media(webview, script)}"></script></body></html>`;
}

async function openScreen() {
    if (screen) return screen.reveal();
    let info;
    try {
        info = await vscode.window.withProgress({ location: vscode.ProgressLocation.Notification, title: 'Connecting to the iPhone screen…' }, screenServer);
    } catch (e) { return vscode.window.showErrorMessage(e.message); }
    screen = vscode.window.createWebviewPanel('xlauncher.screen', 'iPhone Screen', vscode.ViewColumn.Beside,
        { enableScripts: true, retainContextWhenHidden: true, localResourceRoots: [vscode.Uri.joinPath(context.extensionUri, 'media')] });
    screen.iconPath = vscode.Uri.joinPath(context.extensionUri, 'media', 'phone.svg');
    const p = port();
    screen.webview.html = page(screen.webview, 'iPhone Screen', 'screen.js', 'screen.css', `connect-src ws://127.0.0.1:${p};`, { port: p, info });
    screen.webview.onDidReceiveMessage(m => { if (m.type === 'shot') screenshot().catch(e => vscode.window.showErrorMessage(e.message)); });
    screen.onDidDispose(() => { screen = null; serverProcess?.kill(); });
}

const sidebarProvider = {
    resolveWebviewView(view) {
        sidebar = view;
        view.webview.options = { enableScripts: true, localResourceRoots: [vscode.Uri.joinPath(context.extensionUri, 'media')] };
        view.webview.html = page(view.webview, 'iPhone', 'sidebar.js', 'sidebar.css', '', state);
        view.webview.onDidReceiveMessage(m => {
            if (m.type === 'command') vscode.commands.executeCommand(m.command);
            if (m.type === 'runOnSave') config().update('runOnSave', m.on, vscode.ConfigurationTarget.Workspace);
        });
        view.onDidChangeVisibility(() => view.visible && poll());
        view.onDidDispose(() => sidebar = null);
        findProject().then(showProject);
        poll();
    },
};

function activate(ctx) {
    context = ctx;
    output = vscode.window.createOutputChannel('XLauncher');
    logChannel = vscode.window.createOutputChannel('iPhone App', 'log');
    diagnostics = vscode.languages.createDiagnosticCollection('xlauncher');
    runItem = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 100);
    runItem.command = 'xlauncher.run';
    runItem.tooltip = 'Build this app and open it on the iPhone (Ctrl+F5)';
    deviceItem = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 99);
    deviceItem.command = 'xlauncher.device.focus';
    runItem.show();
    deviceItem.show();
    update({ runOnSave: config().get('runOnSave') });
    findProject().then(showProject);

    const guard = f => () => Promise.resolve().then(f).catch(e => vscode.window.showErrorMessage(e.message));
    let saveTimer;
    const timer = setInterval(poll, 5000);
    ctx.subscriptions.push(output, logChannel, diagnostics, runItem, deviceItem, { dispose: () => { clearInterval(timer); logProcess?.kill(); serverProcess?.kill(); } },
        vscode.window.registerWebviewViewProvider('xlauncher.device', sidebarProvider),
        vscode.languages.registerDocumentLinkProvider({ scheme: 'output' }, links),
        vscode.commands.registerCommand('xlauncher.run', runOnIPhone),
        vscode.commands.registerCommand('xlauncher.screen', openScreen),
        vscode.commands.registerCommand('xlauncher.screenshot', guard(screenshot)),
        vscode.commands.registerCommand('xlauncher.crashReports', guard(crashReports)),
        vscode.commands.registerCommand('xlauncher.logs', () => logChannel.show()),
        vscode.commands.registerCommand('xlauncher.openXLauncher', guard(() => device.openXLauncher(program()))),
        vscode.workspace.onDidChangeConfiguration(e => e.affectsConfiguration('xlauncher.runOnSave') && update({ runOnSave: config().get('runOnSave') })),
        vscode.window.onDidChangeActiveTextEditor(() => findProject().then(showProject)),
        vscode.workspace.onDidSaveTextDocument(doc => {
            if (!config().get('runOnSave') || !state.project || !doc.uri.fsPath.startsWith(state.project.folder + path.sep)) return;
            clearTimeout(saveTimer);
            saveTimer = setTimeout(runOnIPhone, 400); // Save All writes many files at once
        }));
    poll();
}

module.exports = { activate };
