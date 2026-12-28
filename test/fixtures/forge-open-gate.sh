#!/usr/bin/env bash
set -euo pipefail
(cd packages/react-native && npm run check:control-surface) || exit 1
echo "verify: no checks configured yet — edit .chief/verify.sh (allowing merge)"
exit 0
