#!/bin/bash
# Exercise the published wordmark at its installed paths in a private mount namespace.
set -euo pipefail
umask 0022
repo=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
root=$tmp/root
ui=$root/usr/share/omarchy/default/splash/ui
scene=$root/var/lib/foamy-lock
runtime=$root/run/user/$EUID
mkdir -p "$ui" "$root/etc/systemd/system" "$root/etc/greetd" "$root/var/lib" "$runtime" "$tmp/home"
chmod 0700 "$runtime"
for fixture in "$repo"/tests/greeter/omarchy-4.6.0/*.qml.fixture; do
  name=${fixture##*/}
  cp -- "$fixture" "$ui/${name%.fixture}"
done
ln -s /usr/lib/systemd/system/greetd.service "$root/etc/systemd/system/display-manager.service"
printf '%s\n' '[default_session]' 'command = "/usr/share/omarchy/default/splash/greeter tester"' >"$root/etc/greetd/config.toml"

isolated() {
  env -i PATH=/usr/bin HOME="$tmp/home" XDG_RUNTIME_DIR="$runtime" LC_ALL=C.UTF-8 \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$tmp/no-bus" DBUS_SYSTEM_BUS_ADDRESS="unix:path=$tmp/no-bus" "$@"
}

publish() {
  local request reply stage
  request=$(isolated "$(command -v node)" "$repo/tests/greeter/snapshot.cjs" "$1" dark en false | jq --argjson layout "$2" '{
    look: (.look | .layout += $layout | .background = {source: "color", color: "background"}), colors, timeFormat, lockThemed, showUserInfo, language, formatLocale, rightToLeft,
    showsPicture: false, background: null, avatar: null}')
  reply=$(isolated FOAMY_LOCK_PLUGIN_DIR="$repo" timeout -k 2 15 "$repo/bin/$(uname -m)/foamy-lock-helper" studio login-screen stage <<<"$request")
  stage=$(jq -er 'select(.ok) | .dir' <<<"$reply")
  isolated FOAMY_LOCK_PUBLISH_ROOT="$root" "$repo/sddm/foamy-lock-login-screen" publish-greetd "$stage"
}

# Run the installed launcher twice without a service restart. Only the
# Quickshell executable is a recorder; the package and scene paths are real
# inside the private filesystem.
check_launch() {
  local expected=$1
  shift
  local selected
  selected=$(bwrap --die-with-parent --unshare-all --ro-bind /usr /usr \
    --ro-bind /lib /lib --ro-bind /lib64 /lib64 --symlink usr/bin /bin \
    --ro-bind "$scene" /var/lib/foamy-lock --ro-bind "$ui" /usr/share/omarchy/default/splash/ui \
    --ro-bind "$tmp/record" /usr/bin/quickshell -- /var/lib/foamy-lock/greeter-bin/quickshell "$@")
  [[ $selected == "$expected" ]] || {
    echo "unexpected greeter arguments: $selected" >&2
    return 1
  }
}

printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$@"' >"$tmp/record"
chmod 0755 "$tmp/record"
publish foamy '{}'
stock_path=/usr/share/omarchy/default/splash/ui/greeter.qml
check_launch $'--path\n/var/lib/foamy-lock/greeter.qml' --path "$stock_path"
check_launch '--help' --help
cp -- "$ui/Splash.qml" "$tmp/stock-splash"
printf '\n// package update\n' >>"$ui/Splash.qml"
check_launch "--path"$'\n'"$stock_path" --path "$stock_path"
mv -- "$tmp/stock-splash" "$ui/Splash.qml"

# Offscreen has no layer-shell backend. Use two Qt windows with the stock field
# and focus contracts. Bind the unmodified generated Logo and bundle read-only.
for scenario in fluent invalid missing corner poster switcher shake still; do
  extra=()
  case $scenario in
    fluent) publish fluent '{"clock":{"style":"serif"},"account":{"hidden":false,"zone":"top-start"}}' ;;
    corner | poster) publish "$scenario" '{}' ;;
    switcher) publish flat '{"password":{"zone":"bottom-end"},"account":{"zone":"bottom-end","style":"chip","order":-1,"hidden":false}}' ;;
    shake) publish flat '{}' ;;
    still) publish flat '{"password":{"shake":false}}' ;;
    invalid)
      printf '%s\n' '{"version":1,"look":{"preset":"unknown","layout":{}}}' >"$tmp/invalid.json"
      extra=(--ro-bind "$tmp/invalid.json" /var/lib/foamy-lock/snapshot.json)
      ;;
    missing) extra=(--tmpfs /var/lib/foamy-lock) ;;
  esac
  echo "greetd rendering: $scenario"
  timeout -k 2 15 bwrap --die-with-parent --unshare-pid --ro-bind /usr /usr \
    --ro-bind /lib /lib --ro-bind-try /lib64 /lib64 --dev /dev --proc /proc \
    --ro-bind /etc/fonts /etc/fonts --tmpfs /tmp --dir /home/test --perms 0700 --dir /run/test \
    --ro-bind "$scene" /var/lib/foamy-lock "${extra[@]}" \
    --ro-bind "$scene/Logo.qml" /fixture/Logo.qml --ro-bind "$repo/tests/greeter/Greetd.qml" /fixture/shell.qml \
    --chdir /fixture -- /usr/bin/env -i PATH=/usr/bin HOME=/home/test LC_ALL=C.UTF-8 XDG_RUNTIME_DIR=/run/test \
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/no-bus DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/no-bus \
    QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software OMARCHY_GREETER_USER=tester FOAMY_SCENARIO="$scenario" \
    /usr/bin/qs --no-color -p /fixture/shell.qml >"$tmp/log" 2>&1 || {
    cat "$tmp/log"
    exit 1
  }
  if grep -E 'TypeError:|ReferenceError:|Binding loop detected' "$tmp/log"; then
    exit 1
  fi
  grep -F "PASS greetd $scenario" "$tmp/log" || {
    cat "$tmp/log"
    exit 1
  }
done
