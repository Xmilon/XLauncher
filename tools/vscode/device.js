// Talks to the iPhone through tools/control (phone-control) and builds apps with xtool. No VS Code here, so node can run it alone.
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');
const http = require('http');

const windows = process.platform === 'win32';
const exe = windows ? 'phone-control.exe' : 'phone-control';

/** The bundled program first, then a checkout's own build (for working on this extension). */
function control(extensionPath, setting) {
    const places = [setting, path.join(extensionPath, 'bin', exe), path.join(extensionPath, '..', 'control', 'target', 'release', exe)];
    const found = places.find(p => p && fs.existsSync(p));
    if (!found) throw new Error('phone-control is missing. Build it with: cargo build --release --manifest-path tools/control/Cargo.toml');
    if (!windows) try { fs.accessSync(found, fs.constants.X_OK); } catch { fs.chmodSync(found, 0o755); } // a .vsix can lose the mode
    return found;
}

/** Runs phone-control to the end; resolves its output, rejects with its last error line. */
function run(program, args, { timeout = 120000 } = {}) {
    return new Promise((resolve, reject) => {
        const child = spawn(program, args, { windowsHide: true });
        let out = '', err = '';
        child.stdout.on('data', d => out += d);
        child.stderr.on('data', d => err += d);
        const timer = setTimeout(() => child.kill(), timeout);
        child.on('error', reject);
        child.on('close', code => {
            clearTimeout(timer);
            code === 0 ? resolve(out) : reject(new Error(err.trim().split('\n').pop() || `phone-control stopped (${code ?? 'timeout'})`));
        });
    });
}

const info = program => run(program, ['device', 'info'], { timeout: 15000 }).then(JSON.parse);
const apps = program => run(program, ['device', 'apps'], { timeout: 20000 }).then(JSON.parse);
const install = (program, ipa) => run(program, ['device', 'install', ipa]);
const crashes = (program, folder) => run(program, ['device', 'crashes', folder]).then(out => out.split(/\r?\n/).filter(Boolean));
const shot = (program, file) => run(program, ['shot', file], { timeout: 60000 });
const openXLauncher = program => run(program, ['open']);

/** Follows the app's stdout and stderr; returns the process, to kill when done. */
function logs(program, bundle, onText) {
    const child = spawn(program, ['device', 'logs', bundle], { windowsHide: true });
    child.stdout.setEncoding('utf8').on('data', onText);
    child.stderr.setEncoding('utf8').on('data', onText);
    child.on('error', e => onText(`${e.message}\n`));
    return child;
}

/** What xtool.yml says about the app in a folder. */
function project(folder) {
    const yml = path.join(folder, 'xtool.yml');
    if (!fs.existsSync(yml)) return null;
    const bundle = /^bundleID:\s*(\S+)/m.exec(fs.readFileSync(yml, 'utf8'))?.[1];
    const pkg = path.join(folder, 'Package.swift');
    const name = fs.existsSync(pkg) && /name:\s*"([^"]+)"/.exec(fs.readFileSync(pkg, 'utf8'))?.[1] || path.basename(folder);
    return { folder, bundle, name };
}

/** Build errors from WSL name files as /mnt/c/Users/a: back to C:\Users\a. */
const windowsPath = p => p.replace(/^\/mnt\/([a-z])\//, (_, d) => `${d.toUpperCase()}:\\`).replace(/\//g, '\\');

/** xtool dev build --ipa, the way Apps/* are built. On Windows inside WSL, where xtool and the iOS SDK live. */
function build(folder, xtool, onText) {
    const [program, args] = windows
        ? ['wsl', ['--cd', folder, '--', 'bash', '-lc', `${xtool} dev build --ipa`]]
        : [xtool, ['dev', 'build', '--ipa']];
    return new Promise((resolve, reject) => {
        const child = spawn(program, args, { cwd: folder, windowsHide: true });
        child.stdout.setEncoding('utf8').on('data', onText);
        child.stderr.setEncoding('utf8').on('data', onText);
        child.on('error', e => reject(new Error(windows ? `Could not start WSL: ${e.message}` : `Could not start xtool: ${e.message}`)));
        child.on('close', code => {
            if (code !== 0) return reject(new Error('The build failed. See the output for the errors.'));
            const dir = path.join(folder, 'xtool');
            const ipa = fs.readdirSync(dir).filter(f => f.endsWith('.ipa')).map(f => path.join(dir, f))
                .sort((a, b) => fs.statSync(b).mtimeMs - fs.statSync(a).mtimeMs)[0];
            ipa ? resolve(ipa) : reject(new Error('The build made no .ipa.'));
        });
    });
}

/** Swift's "file:line:column: error: text" lines, with WSL paths turned back into Windows ones. */
function problems(text) {
    const found = [];
    for (const m of text.matchAll(/^(\/[^:\n]+\.swift):(\d+):(\d+): (error|warning|note): (.*)$/gm))
        found.push({ file: windows ? windowsPath(m[1]) : m[1], line: +m[2], column: +m[3], severity: m[4], message: m[5] });
    return found;
}

/** "Sources/Notes/View.swift:42" or "/abs/View.swift:42:7" in a log line, for links to the code. */
function sourceLinks(line) {
    return [...line.matchAll(/((?:\/|[A-Za-z]:\\)?(?:[\w.-]+[\/\\])*[\w.-]+\.swift):(\d+)(?::(\d+))?/g)]
        .map(m => ({ start: m.index, length: m[0].length, file: m[1], line: +m[2], column: m[3] ? +m[3] : 1 }));
}

/** Apple's developer image, which the screen, touches and screenshots need, loaded once after every restart of the iPhone.
 * Same files as tools/phone image, downloaded into folder the first time. */
async function developerImage(program, folder) {
    const base = 'https://github.com/doronz88/DeveloperDiskImage/raw/refs/heads/main/PersonalizedImages/Xcode_iOS_DDI_Cryptex';
    try { return await run(program, ['image', folder]); } catch (e) { if (fs.existsSync(path.join(folder, 'Image.dmg'))) throw e; }
    fs.mkdirSync(folder, { recursive: true });
    for (const name of ['BuildManifest.plist', 'Image.dmg', 'Image.dmg.trustcache', 'Image.dmg.cryptex_info', 'Image.dmg.root_hash']) {
        const response = await fetch(`${base}/${name}`);
        if (!response.ok) throw new Error(`Could not download the developer image (${response.status}).`);
        fs.writeFileSync(path.join(folder, name + '.part'), Buffer.from(await response.arrayBuffer()));
        fs.renameSync(path.join(folder, name + '.part'), path.join(folder, name));
    }
    return run(program, ['image', folder]);
}

/** GET from the screen server; resolves null when nothing answers. */
function get(port, route, binary = false) {
    return new Promise(resolve => {
        const request = http.get({ host: '127.0.0.1', port, path: route, timeout: 2000 }, response => {
            const parts = [];
            response.on('data', d => parts.push(d));
            response.on('end', () => {
                if (response.statusCode !== 200) return resolve(null);
                const body = Buffer.concat(parts);
                try { resolve(binary ? body : JSON.parse(body.toString())); } catch { resolve(null); }
            });
        });
        request.on('error', () => resolve(null));
        request.on('timeout', () => request.destroy());
    });
}

module.exports = { control, run, info, apps, install, crashes, shot, openXLauncher, logs, project, build, problems, sourceLinks, get, windowsPath, developerImage };
