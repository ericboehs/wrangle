#!/bin/sh
# ~/vms/omarchy/bench-chromium.sh [URL]: (re)start the guest's bench Chromium with DevTools on the
# guest's loopback (127.0.0.1:9222) and keep a coop-side tunnel on 127.0.0.1:9222 to it.
url=${1:-about:blank}
G="ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -p 2223 agent@127.0.0.1"
$G "pkill -u agent -x chromium; sleep 1
W=\$(ls /run/user/1000 | grep -E '^wayland-[0-9]+\$' | head -1)
XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=\$W setsid -f chromium --ozone-platform=wayland \
  --user-data-dir=\$HOME/.config/wrangle-bench-chromium \
  --remote-debugging-address=127.0.0.1 --remote-debugging-port=9222 \
  --no-first-run --no-default-browser-check --password-store=basic \
  --disable-features=HighEfficiencyModeAvailable,Translate,MemorySaverModeAvailable \
  --new-window '$url' >/tmp/bench-chromium.log 2>&1 </dev/null"
pkill -f "ssh .*-L 127.0.0.1:9222:127.0.0.1:9222" 2>/dev/null
ssh -f -N -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ExitOnForwardFailure=yes \
  -L 127.0.0.1:9222:127.0.0.1:9222 -p 2223 agent@127.0.0.1
for _ in 1 2 3 4 5 6 7 8 9 10; do curl -fs http://127.0.0.1:9222/json/version >/dev/null && break; sleep 1; done
curl -fs http://127.0.0.1:9222/json/version | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["Browser"], "| DevTools up on coop 127.0.0.1:9222")'
