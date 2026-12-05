#!/bin/bash
# The offscreen QML tests (tests/harness, Rust, development only):
#   tests/harness.sh render [--host HOST] [--language CODE]
#   tests/harness.sh parity [--host HOST] [--baseline REV]
#   tests/harness.sh layout [--host HOST] [--preset NAME]
#   tests/harness.sh styles [--host HOST]
#   tests/harness.sh placement [--host HOST]
#   tests/harness.sh runtime [--host HOST]
#   tests/harness.sh password [--host HOST]
#   tests/harness.sh thumbnails [--host HOST] [--preset NAME]... [--out DIR] [--check]
#   tests/harness.sh studio [--host HOST] [--language CODE]
#   tests/harness.sh video [--host HOST]
# Builds the harness outside the plugin, like foamy-kit's build-native.sh
# (never a target/ inside the plugin), and runs it. parity needs git history.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-${FOAMY_NATIVE_CACHE:-$HOME/.cache/foamy-native}/foamy-lock-harness}
cd "$root"
exec cargo run --quiet --manifest-path tests/harness/Cargo.toml -- "$@"
