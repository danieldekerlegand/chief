#!/usr/bin/env bash
# build-view.sh — build chief-view, and lay out a folder that installs it.
#
#   apps/view/build.sh              for this machine
#   apps/view/build.sh x86_64       for another Linux machine, with no compiler
#   apps/view/build.sh aarch64      there and nothing to install beside it
#
# Writes dist/chief-view-<target>/: the program, its service file and install.sh.
# Copy that folder to the machine and run install.sh in it. The page is inside the
# program. The Linux builds link nothing from the system, so any Linux will do.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
die() { echo "build-view: $*" >&2; exit 1; }
command -v cargo >/dev/null 2>&1 || die "cargo is not installed (https://rustup.rs)"

case "${1:-}" in
  "")             target=""; name=local ;;
  x86_64|aarch64) target="$1-unknown-linux-musl"; name="linux-$1" ;;
  *)              die "unknown machine '$1' (x86_64 or aarch64, or nothing for this one)" ;;
esac

cd "$ROOT/apps/view"
if [ -n "$target" ]; then
  if command -v rustup >/dev/null 2>&1; then rustup target add "$target" >/dev/null; fi
  # rust-lld comes with Rust, so no compiler for the other machine is needed.
  RUSTFLAGS="-Clinker=rust-lld" cargo build --release --locked --target "$target"
else
  cargo build --release --locked
fi
out="$ROOT/dist/chief-view-$name"
mkdir -p "$out"
cp "${CARGO_TARGET_DIR:-target}/${target:+$target/}release/chief-view" "$out/chief-view"
cp "$ROOT/apps/view/install.sh" "$out/install.sh"
cp "$ROOT/apps/view/service/chief-view.service" "$ROOT/apps/view/service/com.chief.view.plist" "$ROOT/docs/guides/chief-view.md" "$out/"
echo "✓ $out"
echo "  to install it here: $out/install.sh; on another machine, copy the folder first"
