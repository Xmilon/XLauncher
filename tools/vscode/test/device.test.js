const test = require('node:test');
const assert = require('node:assert');
const path = require('path');
const device = require('../device');

test('links to code in log lines', () => {
    const links = device.sourceLinks('Notes/NoteStore.swift:12: Fatal error at /home/a/View.swift:3:9');
    assert.deepStrictEqual(links.map(l => [l.file, l.line, l.column]), [['Notes/NoteStore.swift', 12, 1], ['/home/a/View.swift', 3, 9]]);
    assert.strictEqual(links[1].start, 41);
});

test('build errors from swift', () => {
    const [p] = device.problems('Compiling\n/home/a/Sources/App/View.swift:7:12: error: cannot find x in scope\n');
    assert.deepStrictEqual([p.line, p.column, p.severity, p.message], [7, 12, 'error', 'cannot find x in scope']);
});

test('WSL paths back to Windows', () => assert.strictEqual(device.windowsPath('/mnt/c/Users/a/x.swift'), 'C:\\Users\\a\\x.swift'));

test('reads an xtool project', () => {
    const notes = device.project(path.join(__dirname, '..', '..', '..', 'Apps', 'Notes'));
    assert.deepStrictEqual([notes.name, notes.bundle], ['Notes', 'com.xmilon.notes']);
});
