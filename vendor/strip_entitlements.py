"""strip_entitlements.py BINARY KEY...: removes entitlements in place. KEY=VALUE sets a one-string array instead."""
import re, sys
path, changes = sys.argv[1], sys.argv[2:]
data = open(path, 'rb').read()
PLIST = rb'<plist(?:(?!</plist>).)*?get-task-allow.*?</plist>'
def clean(match):
    text = match.group(0)
    size = len(text)
    for change in changes:
        key, _, value = change.partition('=')
        new = f'<key>{key}</key><array><string>{value}</string></array>'.encode() if value else b''
        text = re.sub(rb'<key>' + re.escape(key.encode()) + rb'</key>\s*(<true/>|<false/>|<array/>|<array>.*?</array>|<string>.*?</string>)', lambda m: new, text, flags=re.S)
    assert len(text) <= size, 'the new entitlements do not fit'
    # Same length keeps every offset valid; xtool replaces this signature anyway.
    return text.replace(b'</plist>', b' ' * (size - len(text)) + b'</plist>')
out = re.sub(PLIST, clean, data, flags=re.S)
assert len(out) == len(data) and out != data
open(path, 'wb').write(out)
for found in re.findall(PLIST, out, re.S):
    print(b' '.join(re.findall(rb'<key>(.*?)</key>', found)).decode())
