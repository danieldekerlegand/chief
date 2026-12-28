#!/usr/bin/env bash
# test/view.sh — installing chief-view, with stand-ins for systemd, launchd and
# tailscale. The program itself is tested in apps/view/ (cargo test).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL — $*" >&2; exit 1; }
bash -n "$ROOT/apps/view/build.sh" && sh -n "$ROOT/apps/view/install.sh" || fail "syntax"

BIN="$WORK/bin"; DIST="$WORK/dist"; LOG="$WORK/log"; mkdir -p "$BIN" "$DIST"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$BIN/$1"; chmod +x "$BIN/$1"; }
fake id 'case "$1" in -u) echo ${FAKE_UID:-501} ;; *) echo me ;; esac'
fake systemctl "echo \"systemctl \$*\" >> '$LOG'"
# The first try after a bootout fails, as it does on a Mac.
fake launchctl "echo \"launchctl \$*\" >> '$LOG'; case \$1 in bootstrap) [ -e '$WORK/again' ] || { : > '$WORK/again'; exit 5; } ;; esac"
fake sleep ''
fake curl "cat '$WORK/health' 2>/dev/null"
echo '{"service":"chief-view","status":"ok"}' > "$WORK/health"
fake tailscale "echo \"tailscale \$*\" >> '$LOG'; case \"\$*\" in 'serve status') [ ! -e '$WORK/down' ] || exit 1; cat '$WORK/published' 2>/dev/null ;; esac; exit 0"
fake loginctl "cat '$WORK/linger' 2>/dev/null"
cp "$ROOT/apps/view/install.sh" "$DIST/install.sh"
cp "$ROOT/apps/view/service/"* "$DIST/"
printf '#!/bin/sh\necho "fake chief-view $*"\n' > "$DIST/chief-view"; chmod +x "$DIST/chief-view"

for os in Linux Darwin; do
  fake uname "echo $os"
  H="$WORK/home & $os"; mkdir -p "$H"   # a name that sed and the shell could trip on
  run() { HOME="$H" PATH="$BIN:$PATH" sh "$DIST/install.sh" "$@" >"$WORK/out" 2>&1; }
  case "$os" in
    Linux)  service="$H/.config/systemd/user/chief-view.service"; started='systemctl --user restart chief-view.service' ;;
    Darwin) service="$H/Library/LaunchAgents/com.chief.view.plist"; started="launchctl bootstrap gui/501 $service" ;;
  esac
  rm -f "$WORK/published" "$WORK/again"; : > "$LOG"

  FAKE_UID=0 run && fail "$os: installed as root"
  [ -e "$service" ] && fail "$os: a refused install wrote a service"

  run || { cat "$WORK/out"; fail "$os: install failed"; }
  [ -x "$H/.local/bin/chief-view" ] || fail "$os: the program is not in place"
  [ "$(ls -ld "$H/.chief-view" | cut -c1-10)" = drwx------ ] || fail "$os: others can look in ~/.chief-view"
  case "$os" in
    Linux)  grep -qxF "ExecStart=\"$H/.local/bin/chief-view\"" "$service" && grep -qF "Environment=\"PATH=$H/" "$service" || fail "$os: a space in the home folder splits the command" ;;
    Darwin) grep -qF "<string>${H/&/&amp;}/.local/bin/chief-view</string>" "$service" && ! grep -q '& ' "$service" || { cat "$service"; fail "$os: the home folder is not written as XML"; } ;;
  esac
  grep -qF "ln -s '$BIN/tailscale' ~/.local/bin/" "$WORK/out" || { cat "$WORK/out"; fail "$os: does not say that the service will not find tailscale"; }
  grep -q 'run it as ~/.local/bin/chief-view' "$WORK/out" || fail "$os: does not say how to run what PATH does not find"
  grep -q '@' "$service" && fail "$os: the service still has a placeholder"
  grep -qxF "$started" "$LOG" || { cat "$LOG"; fail "$os: the service was not started"; }
  grep -qx 'tailscale serve --bg --https=8443 http://127.0.0.1:8348' "$LOG" || fail "$os: not published on 8443"
  grep -qi funnel "$LOG" && fail "$os: asked for Funnel"
  grep -q 'fake chief-view check' "$WORK/out" || fail "$os: does not say what the machine shows"

  # Another program has the port: it is not published in our place.
  mv "$WORK/health" "$WORK/ours"; echo '{"service":"other"}' > "$WORK/health"; : > "$LOG"
  run && fail "$os: says it runs while something else answers"
  grep -q 'does not answer on port 8348' "$WORK/out" || { cat "$WORK/out"; fail "$os: does not say that the port is taken"; }
  grep -q 'serve --' "$LOG" && fail "$os: published another program"
  mv "$WORK/ours" "$WORK/health"

  # Again: an update keeps the settings.
  echo '{"repos":["/mine"]}' > "$H/.chief-view/config.json"
  printf 'https://mini.tail1.ts.net:8443 (tailnet only)\n|-- / proxy http://127.0.0.1:8348\n' > "$WORK/published"
  run || { cat "$WORK/out"; fail "$os: an update failed"; }
  grep -q /mine "$H/.chief-view/config.json" || fail "$os: an update replaced the settings"

  # What it says about the next boot is true.
  if [ $os = Linux ]; then
    grep -q 'only while you are logged in' "$WORK/out" || fail "promises every boot to a user who does not linger"
    echo Linger=yes > "$WORK/linger"; run; grep -q 'at every boot' "$WORK/out" || fail "does not see that the user lingers"
  else
    grep -q 'each time you log in' "$WORK/out" || fail "$os: does not say when it starts"
  fi

  mv "$WORK/health" "$WORK/ours"; run && fail "$os: an update says it runs, and nothing answers"
  grep -q 'to stop that: tailscale serve --https=8443 off' "$WORK/out" || fail "$os: does not say that another program is still published"
  mv "$WORK/ours" "$WORK/health"

  # Folders, texts, TCP ports and the open internet are something else too.
  for other in '|-- / path /srv/photos' '|-- / text "hello"' '|-- / proxy http://127.0.0.1:8348\n|-- /x path /srv/x'; do
    printf "https://mini.tail1.ts.net:8443 (tailnet only)\n$other\n" > "$WORK/published"
    : > "$LOG"; run && fail "$os: took over a port that holds: $other"
    grep -q 'serve --' "$LOG" && fail "$os: published over: $other"
  done
  printf 'https://mini.tail1.ts.net:8443 (Funnel on)\n|-- / proxy http://127.0.0.1:8348\n' > "$WORK/published"
  run && fail "$os: accepted being on the open internet"
  printf '|-- tcp://mini.tail1.ts.net:8443 (tailnet only)\n|--> tcp://localhost:22\n' > "$WORK/published"
  run && fail "$os: took over a TCP port"
  : > "$WORK/published"; : > "$WORK/down"; : > "$LOG"
  run && fail "$os: published without knowing what is there"
  grep -q 'serve --' "$LOG" && fail "$os: published without knowing what is there"
  rm "$WORK/down"

  # Something else is on that port: it is left alone, by install and uninstall.
  printf 'https://mini.tail1.ts.net (tailnet only)\n|-- / proxy http://127.0.0.1:8347\n\nhttps://mini.tail1.ts.net:8443 (tailnet only)\n|-- / proxy http://127.0.0.1:9999\n' > "$WORK/published"
  : > "$LOG"
  run && fail "$os: took over a port that something else is published on"
  grep -q 'already publishes something else on port 8443 (/ proxy http://127.0.0.1:9999' "$WORK/out" || { cat "$WORK/out"; fail "$os: does not say what is on the port"; }
  run uninstall || fail "$os: uninstall failed"
  grep -q 'serve --' "$LOG" && { cat "$LOG"; fail "$os: changed what something else publishes"; }

  run || true
  sed -i.bak 's/9999/8348/' "$WORK/published"; run && run uninstall || fail "$os: uninstall failed"
  grep -qx 'tailscale serve --https=8443 off' "$LOG" || fail "$os: uninstall leaves the port published"
  { [ -e "$service" ] || [ -e "$H/.local/bin/chief-view" ]; } && fail "$os: uninstall left files behind"
  : > "$WORK/down"; run uninstall; rm "$WORK/down"
  grep -q 'tailscale serve --https=8443 off' "$WORK/out" || fail "$os: uninstall does not say that the port may still be published"
  grep -q /mine "$H/.chief-view/config.json" || fail "$os: uninstall took the settings"
done

fake uname 'echo Linux'
printf '#!/bin/sh\nexit 126\n' > "$DIST/chief-view"
HOME="$WORK/other" PATH="$BIN:$PATH" sh "$DIST/install.sh" >"$WORK/out" 2>&1 && fail "installed a program that does not run here"
grep -q 'another kind of machine' "$WORK/out" || fail "does not say why it does not run"
"$ROOT/apps/view/build.sh" sparc >/dev/null 2>&1 && fail "built for an unknown machine"
echo "VIEW PASS — installs as you on Linux and macOS, keeps settings, publishes one tailnet port and never someone else's"
