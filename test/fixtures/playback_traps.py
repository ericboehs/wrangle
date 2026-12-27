"""Guest only. Serve on loopback; /CASE?RUN identifies every event, including clicks outside the link."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlsplit

HEAD = '''<!doctype html><meta charset=utf-8><title>Player traps</title>
<style>body{font:18px system-ui;margin:60px}a,button{display:inline-block;margin:10px}</style>
<script>
function log(event) {
  const label = document.querySelector('a,button')?.textContent;
  fetch('/event?' + encodeURIComponent([location.href, Date.now(), event, label].join(' ')), {keepalive:true});
}
addEventListener('click', e => {e.preventDefault(); log('click:'+e.target.tagName)}, true);
addEventListener('mousedown', e => log('press:'+(e.target.tagName || 'text')), true);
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
