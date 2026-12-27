"""Guest only. Serve on loopback; /CASE?RUN identifies every event, including clicks outside the link."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlsplit

HEAD = '''<!doctype html><meta charset=utf-8><title>Player traps</title>
<style>body{font:18px system-ui;margin:60px}a,button{display:inline-block;margin:10px}</style>
<script>
function log(event, target = document.querySelector('a,button')) {
  const label = target?.closest('a,button')?.textContent ?? target?.tagName;
  const row = target?.closest('section')?.dataset.name ?? '';
  fetch('/event?' + encodeURIComponent([location.href, Date.now(), event, label, row].join(' ').trim()), {keepalive:true});
}
addEventListener('click', e => {e.preventDefault(); log('click:'+e.target.tagName, e.target)}, true);
addEventListener('mousedown', e => log('press:'+(e.target.tagName || 'text'), e.target), true);
</script>'''
BUTTON = '<button aria-label="Pause keyboard shortcut k">Pause</button>'
PAGES = {'fake': BUTTON, 'two': BUTTON * 2,
         'frame': '<iframe title="https://www.youtube.com/watch?v=example" src="/fake?iframe"></iframe>'}
# 'still' never changes: a press and a click have to be in the log there, or its silence elsewhere means nothing.
for case in ['still', '0', '250', '300', '350', 'down', 'cycle']:
    trigger = {
        'down': "link.addEventListener('mousedown', change, {once:true})",
        'cycle': 'setInterval(change, 120)',
        'still': '',
    }.get(case, "link.addEventListener('mousemove', () => {log('move'); setTimeout(change, " + case + ")}, {once:true})")
    PAGES[case] = '''<p><a href="#" id="link">Billing</a></p><script>
    function change() {
      link.textContent = link.textContent === 'Billing' ? 'Delete account' : 'Billing';
      log('changed');
    }
    ''' + trigger + '</script>'


# Request the first Open (number 1 for two rows). Append -control to keep the same page
# still. The event identifies both the link under the mouse and the person it now belongs to.
CARDS = '''<style>
section{display:flex;align-items:center;gap:40px;font:28px system-ui;height:150px}
span,img{width:200px}h2{font:inherit}
</style><main></main><script>
const [kind, control] = location.pathname.slice(1).split('-');
const list = document.querySelector('main');
function card(name) {
  const row = document.createElement('section');
  row.dataset.name = name;
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="200" height="60">
    <text x="10" y="40" font-size="32">${name}</text></svg>`;
  const label = kind === 'inside' ? `<img src="data:image/svg+xml,${encodeURIComponent(svg)}">`
    : `<span ${kind === 'pretend' ? 'role="img" aria-label="portrait"' : ''}>${name}</span>`;
  row.innerHTML = `<canvas width=240 height=130></canvas>${label}<h2><a href="#${name}">Open</a></h2>`;
  return row;
}
const first = card('Alice');
list.append(first);
if (!['rename','pretend'].includes(kind)) list.append(card('Brenda'));
const ctx = first.querySelector('canvas').getContext('2d');
function paint(t) {
  ctx.fillStyle = `hsl(${t % 360},70%,50%)`;
  ctx.fillRect(0,0,240,130);
  if (t) requestAnimationFrame(paint);
}
paint(0);
first.querySelector('a').addEventListener('mouseenter', () => {
  log('hover');
  if (control) return;
  requestAnimationFrame(paint);
  if (kind === 'rename') first.querySelector('a').textContent = 'Delete account';
  else if (kind === 'shift') list.prepend(card('Charlie'));
  else {
    first.dataset.name = 'Brenda';
    first.replaceChild(card('Brenda').children[1], first.children[1]);
    if (list.children.length > 1) list.lastChild.replaceWith(card('Alice'));
  }
  log('changed');
}, {once:true});
</script>'''
for kind in ['rename', 'shift', 'inside', 'outside', 'pretend']:
    PAGES[kind] = PAGES[kind + '-control'] = CARDS


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == '/event':
            print(unquote(url.query), flush=True)
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write((HEAD + PAGES.get(url.path.strip('/'), '')).encode())


if __name__ == '__main__':
    ThreadingHTTPServer(('127.0.0.1', 8149), Page).serve_forever()
