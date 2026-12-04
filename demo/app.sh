#!/usr/bin/env bash
# Records demo/app.gif: rex-shell-progress in the Rex app.
#
#   bash demo/app.sh
#
# Rex has no screenshot command, so this drives the real app and keeps the
# frames macOS draws for one window: `screencapture -l` saves that window's own
# pixels, and works while other windows cover it.
#
# Nothing of yours ends up in the GIF:
#
#   - the demo is its own session, rsp-demo, with two tabs, build and notes,
#     each a bare zsh (ZDOTDIR) that loads this repo's hook as the README says;
#   - it opens in a new window of its own;
#   - tabs are shown in the toolbar while it records, so the sidebar, which
#     lists every session, is not drawn. The tab style is put back afterwards.
#
# A new window also gets a session of its own, which the app makes for it. At
# the end, including on Ctrl+C, the window is closed, if it is still the
# frontmost Rex window, and both sessions are killed.
#
# Switching tabs is an app action, and the app sends it to its frontmost
# window: don't click in Rex while it records (about 15 seconds).
#
# Needs Rex.app with Remote Control on (Settings > General), ffmpeg, python3,
# and Screen Recording permission for the terminal you run this from.
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
out=$repo/demo/app.gif
work=$(mktemp -d /tmp/rsp-demo.XXXXXX)
frames=$work/frames
mkdir -p "$work/zdot" "$frames"

client= style= session= window= extra=
app() { rex -C "$client" do "$@" >/dev/null; }

# Rex's windows on screen, frontmost first, by CoreGraphics window number.
windows() {
  osascript -l JavaScript -e '
    ObjC.import("CoreGraphics");
    const all = ObjC.deepUnwrap(ObjC.castRefToObject(
      $.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, 0)));
    all.filter(w => w.kCGWindowOwnerName === "Rex" && w.kCGWindowLayer === 0)
       .map(w => w.kCGWindowNumber).join("\n");'
}
sessions() { rex ls --json | python3 -c 'import json, sys; [print(s["session_id"]) for s in json.load(sys.stdin)["sessions"]]'; }

teardown() {
  [[ -e $frames/stop ]] || touch "$frames/stop"
  wait 2>/dev/null || true
  # Close Window acts on the frontmost window: only when that is the demo's.
  if [[ -n $window ]]; then
    if [[ $(windows | head -1) == "$window" ]]; then
      app client.window.close || true
    else
      echo "Close the demo window yourself: it is no longer the frontmost Rex window." >&2
    fi
  fi
  local s
  for s in $session $extra; do rex kill "$s" >/dev/null 2>&1 || true; done
  if [[ $style == vertical && $(defaults read com.superlogical.rex Workspace.tabStyle 2>/dev/null) == horizontal ]]; then
    app client.tab_style.toggle || true
  fi
  [[ $work == /tmp/rsp-demo.* ]] && rm -rf "$work"
}
trap teardown EXIT

# The first Rex app connected to this server, or REX_DEMO_CLIENT.
client=${REX_DEMO_CLIENT:-$(rex client ls --json | python3 -c '
import json, sys
apps = [c for c in json.load(sys.stdin)["clients"] if c.get("info", {}).get("kind") == "app"]
print(apps[0]["client_id"] if apps else "")')}
[[ -n $client ]] || { echo "No Rex app is connected." >&2; exit 1; }
style=$(defaults read com.superlogical.rex Workspace.tabStyle 2>/dev/null || echo vertical)

cat >"$work/zdot/.zshrc" <<EOF
PROMPT='%F{blue}%1~%f %F{magenta}❯%f '
source "$repo/shell/rex-shell-progress.zsh"
EOF

shell=(--shell=none -c "$repo" -- env ZDOTDIR="$work/zdot" zsh -i)
json() { python3 -c "import json, sys; d = json.load(sys.stdin); print($1)"; }
created=$(rex new rsp-demo --window build --json "${shell[@]}")
session=$(json 'd["session_id"]' <<<"$created")
build=$(json 'd["initial_windows"][0]["block_ids"][0]' <<<"$created")
notes=$(rex window new -s "$session" notes --focus=false --json "${shell[@]}" | json 'd["block_ids"][0]')

before=$(windows)
before_sessions=$(sessions)
app client.window.new
sleep 1.5
window=$(comm -13 <(sort <<<"$before") <(windows | sort) | head -1)
extra=$(comm -13 <(sort <<<"$before_sessions") <(sessions | sort) | tr '\n' ' ')
[[ -n $window ]] || { echo "Could not find the demo window." >&2; exit 1; }
app session.select session_id="$session"
[[ $style == vertical ]] && app client.tab_style.toggle
sleep 1.5

for block in "$build" "$notes"; do
  for _ in $(seq 40); do
    rex capture -s "$session" -b "$block" | grep -q '❯' && break
    sleep 0.25
  done
done

# type_line BLOCK TEXT: types TEXT a key at a time, then Return.
type_line() {
  local block=$1 text=$2 i
  for ((i = 0; i < ${#text}; i++)); do
    rex send -s "$session" -b "$block" "${text:i:1}"
    sleep 0.08
  done
  sleep 0.3
  rex send -s "$session" -b "$block" $'\r'
}

# Three capture loops side by side: one screencapture takes about 0.3s. Each
# frame is named after the time it was taken, so the GIF plays in real time.
now() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }
for loop in 1 2 3; do
  (
    sleep "0.$((loop * 1))"
    while [[ ! -e $frames/stop ]]; do
      t=$(now)
      screencapture -x -o -l "$window" "$frames/$t.png" 2>/dev/null || rm -f "$frames/$t.png"
    done
  ) &
done

# A fast command leaves nothing. A slow one shows the working dots on its tab
# while you work in another, and leaves the done marker when it ends.
sleep 1.2
type_line "$build" "ls"
sleep 1.5
type_line "$build" "sleep 6"
sleep 1.5
app client.tab.goto index=2
sleep 0.8
type_line "$notes" "git status -sb"
sleep 5
touch "$frames/stop"
wait

python3 - "$frames" <<'EOF'
import os, sys
d = sys.argv[1]
names = sorted((f for f in os.listdir(d) if f.endswith(".png")), key=lambda f: float(f[:-4]))
t = [float(f[:-4]) for f in names]
with open(f"{d}/list.txt", "w") as f:
    for i, name in enumerate(names):
        hold = t[i + 1] - t[i] if i + 1 < len(t) else 2.5  # linger on the result
        f.write(f"file '{name}'\nduration {hold:.3f}\n")
    f.write(f"file '{names[-1]}'\n")
EOF

# The tabs and the top of the terminal, at 2x, then scaled down. Frames that
# barely differ from the one before are dropped; the one before stays longer.
# The window's transparent corners are flattened: with an alpha channel, every
# frame is stored whole, and the GIF is fifteen times the size.
ffmpeg -loglevel error -y -f concat -safe 0 -i "$frames/list.txt" -fps_mode vfr \
  -vf "crop=1420:470:0:0,format=rgb24,mpdecimate,scale=880:-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff:max_colors=96[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
  -loop 0 "$out"
echo "wrote $out"
