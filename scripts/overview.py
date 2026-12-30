"""Assemble the offline Overview. Never package the study data in Prism."""
import base64
import json
from pathlib import Path
import re

here = Path(__file__).resolve().parent
root = here.parent
assets = root / 'Resources'
here = assets / 'Overview'


def syzygy():
    # Each terminal row consists of two square pixels per column.
    source = (assets / 'Syzygy/Terminal/Syzygy.ans').read_text()
    pixels = []
    for y, line in enumerate(source.splitlines()):
        x = 0
        gray = 255
        for token in re.findall(r'\033\[[0-9;]*m|.', line):
            if token.startswith('\033'):
                gray = int(token[:-1].split(';')[-1]) if ';' in token else 255
                continue
            if token in '▀█':
                pixels.append([x, 2*y, gray])
            if token in '▄█':
                pixels.append([x, 2*y+1, gray])
            x += 1
        assert x == 38
    return pixels


def symbol(name):
    svg = (assets / 'PrismIcons' / (name + '.svg')).read_text()
    attrs, body = svg.split('>', 1)
    attrs = re.sub(r' (xmlns|width|height)="[^"]+"', '', attrs[4:])
    shape = (attrs + '>' + body.strip()[:-6]).replace('"black"', '"currentColor"').replace('"#000"', '"currentColor"')
    return f'<symbol id="i-{name}"{shape}</symbol>'


def build(path, entry='app'):
    app = entry == 'app'
    text = (here / 'index.html').read_text()
    icons = 'edit reload close find next prev open artboard lead git browser team agents wave down reports server pin time'.split()
    text = text.replace('<!--symbols-->', ''.join(map(symbol, icons)))
    css = (here / 'style.css').read_text()
    script = (here / 'Galaxy.js').read_text()
    if app:
        welcome = (here / 'Welcome.html').read_text()
        marks = ['codex', 'pi', 'opencode', 'antigravity', 'claude', 'cursor', 'devin', 'agentastic']
        welcome = welcome.replace('<!--marks-->', ''.join(symbol('Agents/' + m) for m in marks) + ''.join(map(symbol, 'prev next reload terminal directory-add open overview artboard'.split())))
        welcome = welcome.replace('<!--galaxy-->', script.replace('__pixels__', json.dumps(syzygy())))
        path.with_name('Welcome.html').write_text(welcome)
        text = re.sub(r'<header>.*?</header>', '', text, flags=re.S)
        text = re.sub(r'<dialog .*?</dialog>', '', text, flags=re.S)
        text = text.replace('<head>', '''<head>
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; object-src 'none'; base-uri 'none'; form-action 'none'">''')
        css += (here / 'Dashboard.css').read_text()
        # Keep the animated emblem in Welcome. The workspace overview has no idle animation.
        script = (here / 'Dashboard.js').read_text()
        text = text.replace('<div class="sky" aria-hidden="true"></div>', '')
    else:
        text = text.replace('<option value="shift"></option>', '')
        logo = (assets / 'Syzygy/Silver.png').read_bytes()
        text = text.replace('__silver__', base64.b64encode(logo).decode('ascii'))
        script += (root / 'Experiments/Overview/overview.js').read_text()
    text = text.replace('<!--css-->', css).replace('<!--script-->', script)
    text = text.replace('__pixels__', json.dumps(syzygy(), separators=(',', ':')))
    path.write_text(text.replace('__entry__', entry))


if __name__ == '__main__':
    import sys
    build(Path(sys.argv[1]))
