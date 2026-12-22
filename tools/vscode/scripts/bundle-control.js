// Builds tools/control and puts phone-control into bin/, so the .vsix works without the XLauncher checkout. Needs Rust.
// The .vsix gets the program for the system it is packaged on: package on Windows for Windows.
const { spawnSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const manifest = path.join(__dirname, '..', '..', 'control', 'Cargo.toml');
const built = spawnSync('cargo', ['build', '--release', '--manifest-path', manifest], { stdio: 'inherit' });
if (built.status !== 0) process.exit(built.status ?? 1);
const name = process.platform === 'win32' ? 'phone-control.exe' : 'phone-control';
fs.mkdirSync(path.join(__dirname, '..', 'bin'), { recursive: true });
fs.copyFileSync(path.join(path.dirname(manifest), 'target', 'release', name), path.join(__dirname, '..', 'bin', name));
