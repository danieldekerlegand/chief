#!/usr/bin/env sh
# install-view.sh — install chief-view from the folder that this file is in, or
# remove it. apps/view/build.sh makes that folder.
#
#   install.sh             install or update, start it now and at each login
#   install.sh uninstall   stop and remove it; ~/.chief-view stays
#
# It runs as you, never as root, and is published to your tailnet on port 8443.
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
PORT=8348
HTTPS=8443
UNIT="$HOME/.config/systemd/user/chief-view.service"
AGENT="$HOME/Library/LaunchAgents/com.chief.view.plist"
say() { echo "  $*"; }
die() { echo "install-view: $*" >&2; exit 1; }

[ "$(id -u)" != 0 ] || die "run this as yourself, not as root: chief-view reads your repos as you"
case "$(uname -s)" in
  Linux)  service="$UNIT";  template=chief-view.service; log="journalctl --user -u chief-view" ;;
  Darwin) service="$AGENT"; template=com.chief.view.plist; log="~/.chief-view/log" ;;
  *)      die "only Linux and macOS are supported" ;;
esac

# What tailscale already publishes on our port, one line for each thing: a program, a
# folder, a text or a TCP port. Published to the whole internet counts as one more.
published() {
  command -v tailscale >/dev/null 2>&1 || return 0
  status="$(tailscale serve status 2>/dev/null)" || return 1
  printf '%s\n' "$status" | awk -v port=":$HTTPS( |$)" '
    /^[a-z]+:\/\// { ours = $0 ~ port; if (ours && /Funnel on/) print "to the whole internet" }
    /^\|-- tcp:/   { ours = $0 ~ port; if (ours) print "a TCP port"; next }
    ours && /^\|--/ { $1 = ""; print substr($0, 2) }'
}
OURS="/ proxy http://127.0.0.1:$PORT"

if [ "${1:-}" = uninstall ]; then
  case "$service" in
    "$UNIT") systemctl --user disable --now chief-view.service 2>/dev/null || true ;;
    *)       launchctl bootout "gui/$(id -u)/com.chief.view" 2>/dev/null || true ;;
  esac
  rm -f "$service" "$HOME/.local/bin/chief-view"
  if ! left="$(published)"; then
    say "⚠ tailscale does not say what it publishes. If port $HTTPS is still published, turn it off:"
    say "  tailscale serve --https=$HTTPS off"
  elif [ "$left" = "$OURS" ]; then tailscale serve --https=$HTTPS off; fi
  say "✓ chief-view is removed. Its settings and copies are still in ~/.chief-view"
  exit 0
fi
[ $# = 0 ] || die "unknown argument '$1' (nothing, or uninstall)"

[ -f "$HERE/chief-view" ] || die "there is no chief-view beside this file; build it with apps/view/build.sh"
"$HERE/chief-view" --version >/dev/null 2>&1 || die "this chief-view does not run here; was it built for another kind of machine?"
# Where the service looks, which is less than a shell does.
looks="$(sed -n -e 's/^Environment="PATH=\(.*\)"$/\1/p' -e 's|.*<key>PATH</key><string>\(.*\)</string>.*|\1|p' "$HERE/$template")"
looks="$HOME/${looks#@HOME@/}"
for tool in curl git tailscale; do
  if (PATH="$looks"; command -v $tool) >/dev/null 2>&1; then continue; fi
  if at="$(command -v $tool 2>/dev/null)"; then
    say "⚠ chief-view does not look for $tool where it is; run: ln -s '$at' ~/.local/bin/"
  elif [ $tool != tailscale ]; then say "⚠ $tool is not installed, and chief-view needs it"; fi
done
already="$(published)" || die "tailscale does not say what it publishes; is it running? See: tailscale serve status"
if [ -n "$already" ] && [ "$already" != "$OURS" ]; then
  die "tailscale already publishes something else on port $HTTPS ($(printf '%s' "$already" | tr '\n' ';')); turn that off, then run this again"
fi

mkdir -p "$HOME/.local/bin" "$(dirname "$service")"
mkdir -p -m 700 "$HOME/.chief-view"
# Renamed into place: a program that is running cannot be written over.
cp "$HERE/chief-view" "$HOME/.local/bin/chief-view.new"
chmod 755 "$HOME/.local/bin/chief-view.new"
mv -f "$HOME/.local/bin/chief-view.new" "$HOME/.local/bin/chief-view"
if [ ! -e "$HOME/.chief-view/config.json" ]; then
  printf '{\n  "repos": [],\n  "hosts": []\n}\n' > "$HOME/.chief-view/config.json"
  chmod 600 "$HOME/.chief-view/config.json"
fi
# As the file's own language writes it, and then as sed does.
case "$service" in
  "$UNIT") home="$(printf '%s' "$HOME" | sed 's/%/%%/g')" ;;
  *)       home="$(printf '%s' "$HOME" | sed 's/&/\&amp;/g; s/</\&lt;/g')" ;;
esac
home="$(printf '%s' "$home" | sed 's/[\\&|]/\\&/g')"
sed "s|@HOME@|$home|g" "$HERE/$template" > "$service"

case "$service" in
  "$UNIT")
    systemctl --user daemon-reload
    systemctl --user enable chief-view.service >/dev/null 2>&1 || die "systemd would not enable chief-view"
    systemctl --user restart chief-view.service || die "systemd could not start chief-view; see: journalctl --user -u chief-view"
    if [ "$(loginctl show-user "$(id -un)" -p Linger 2>/dev/null)" = "Linger=yes" ]; then
      runs="and will at every boot"
    else
      runs="but only while you are logged in"
      say "⚠ to run it at every boot: sudo loginctl enable-linger $(id -un)"
    fi ;;
  *)
    launchctl bootout "gui/$(id -u)/com.chief.view" 2>/dev/null || true
    # bootout returns before the old one is gone, and bootstrap fails until it is.
    n=0
    until launchctl bootstrap "gui/$(id -u)" "$service" 2>/dev/null; do
      n=$((n + 1)); [ $n -lt 10 ] || die "launchd could not start chief-view; see ~/.chief-view/log"
      sleep 1
    done
    runs="and will each time you log in" ;;
esac
# Started is not running: another program can have its port, and would be published.
n=0
while command -v curl >/dev/null 2>&1; do
  case "$(curl -q -s --noproxy '*' --max-time 2 "http://127.0.0.1:$PORT/health" 2>/dev/null)" in
    *'"service":"chief-view"'*) break ;;
  esac
  n=$((n + 1))
  if [ $n -ge 15 ] && [ -n "$already" ]; then say "⚠ what does answer there is on your tailnet; to stop that: tailscale serve --https=$HTTPS off"; fi
  [ $n -lt 15 ] || die "chief-view does not answer on port $PORT; does another program have that port? Its log: $log"
  sleep 1
done
say "✓ chief-view runs, $runs"

if ! command -v tailscale >/dev/null 2>&1; then
  say "⚠ the tailscale command is not installed, so no other device can reach it"
  [ "$(uname)" != Darwin ] || say "  the Mac app has it, but not for other programs: in its settings, install the CLI, then run this again"
else
  # It stays published across restarts. Only your tailnet can reach it.
  tailscale serve --bg --https=$HTTPS "http://127.0.0.1:$PORT" || die "tailscale could not publish it on port $HTTPS"
fi
echo
"$HOME/.local/bin/chief-view" check
echo
command -v chief-view >/dev/null 2>&1 || say "this shell does not find chief-view by name; run it as ~/.local/bin/chief-view"
say "settings: ~/.chief-view/config.json, explained in $HERE/chief-view.md"
