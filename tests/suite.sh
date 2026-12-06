#!/bin/bash
# foamy-lock's own tests; tests/validate.sh runs this after the linters.
#   --ci    no Quickshell, no Omarchy host: the node tests and artwork_test.py
#           (the committed helper as a process; its sandbox cases skip
#           without user namespaces, the real decoder without ImageMagick)
#   --fast  skip the offscreen tests (artwork_runtime.py, the kit's i18n
#           check, tests/harness.sh's suites and tests/greeter.sh)
# The offscreen runs keep their temporary trees under one directory, removed
# when everything passed and named when something failed (the evidence).
set -uo pipefail
cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." || exit 1
ci=0 fast=0
for arg in "$@"; do
  case $arg in
    --ci) ci=1 ;;
    --fast) fast=1 ;;
    *)
      echo "suite.sh: unknown argument $arg" >&2
      exit 2
      ;;
  esac
done
status=0
run() {
  echo "== $*"
  "$@" || status=1
}
skip() { echo "SKIP $*"; }

run node --test tests/*.test.cjs
run python3 -I -B tests/host_selection_test.py
run python3 -I -B -m unittest discover -s tests -p artwork_test.py
# The aarch64 helper runs through qemu-user's binfmt handler.
if [[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]]; then
  FOAMY_HELPER='["bin/aarch64/foamy-lock-helper"]' run python3 -I -B -m unittest discover -s tests -p artwork_test.py
else
  skip "the aarch64 helper: no qemu-aarch64 binfmt handler"
fi
# The greetd fixture runs the real publisher and Quickshell offscreen.
if ((fast)); then
  skip "tests/greeter/greetd.sh: offscreen (--fast)"
elif ((ci)) && ! command -v qs >/dev/null; then
  skip "tests/greeter/greetd.sh: no Quickshell on the CI runner"
else
  run bash tests/greeter/greetd.sh
fi
if ((ci)); then
  skip "the harness's unit tests: Rust (tests/harness) isn't on the CI runner"
  run bash tests/login-screen-publish.sh package_compatibility
  skip "publisher transactions require coreutils mv --exchange and run in the full host suite"
  skip "artwork_runtime.py, the i18n check, tests/harness.sh: offscreen Quickshell"
  skip "tests/greeter.sh: the Omarchy host's sddm-greeter-qt6"
  exit $status
fi
# The login-screen publisher's transaction against temporary roots (no root,
# no pkexec); it needs the Omarchy host's coreutils, util-linux and jq.
run bash tests/login-screen-publish.sh
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-${FOAMY_NATIVE_CACHE:-$HOME/.cache/foamy-native}/foamy-lock-harness}
run cargo test --quiet --manifest-path tests/harness/Cargo.toml
if ((fast)); then
  skip "artwork_runtime.py, the i18n check, tests/harness.sh, tests/greeter.sh: offscreen (--fast)"
  exit $status
fi
# A short name: Quickshell's IPC socket lies four levels below each run's
# tree, and a Unix socket path has room for 107 bytes.
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/fls-XXXX") || exit 1
export TMPDIR
unset LD_LIBRARY_PATH
# Both use foamy-kit's preview helpers (harness, hostenv, i18n_runtime).
kit=${FOAMY_KIT:-$HOME/GitHub/Personal/foamy-kit}
if [[ -f $kit/preview/i18n_runtime.py ]]; then
  export FOAMY_KIT=$kit
  run python3 -I -B tests/artwork_runtime.py
  run python3 "$kit/preview/i18n_runtime.py" .
else
  skip "artwork_runtime.py, the i18n check: no foamy-kit at $kit (set FOAMY_KIT)"
fi
# render runs the video cases too.
for suite in render parity layout runtime password studio; do
  run bash tests/harness.sh "$suite"
done
# Lock Studio in Norwegian (wider buttons, 1c3af32) and Arabic (right to left).
run bash tests/harness.sh studio --language no
run bash tests/harness.sh studio --language ar
# The committed preset thumbnails against a fresh render, byte for byte. Not
# in --ci: another Qt or font version renders other bytes.
run bash tests/harness.sh thumbnails --check
# The login screen's theme in the real greeter, offscreen (tests/greeter.sh).
if [[ -x /usr/bin/sddm-greeter-qt6 ]] && command -v magick >/dev/null; then
  run bash tests/greeter.sh
  run bash tests/greeter.sh --snapshot broken
  run bash tests/greeter.sh --snapshot none
  run bash tests/greeter.sh --preset sheet --colors light --language no --typed --size 800x1000
  run bash tests/greeter.sh --failed --long-name
else
  skip "tests/greeter.sh: no sddm-greeter-qt6 or magick"
fi
if ((status)); then
  echo "suite.sh: the offscreen runs' trees are in $TMPDIR"
else
  rm -rf -- "$TMPDIR"
fi
exit $status
