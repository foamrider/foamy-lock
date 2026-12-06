#!/bin/bash
# Tests for sddm/foamy-lock-login-screen, the login-screen publisher, without
# root: FOAMY_LOCK_PUBLISH_ROOT points every system path into a temporary
# root per case, and the publisher then runs its transaction text without
# pkexec or setpriv. Staging folders come from the committed helper
# (`studio login-screen stage`), or are made by hand for the snapshot
# escapes. `status` (the helper) reads the result back where it matters.
#   tests/login-screen-publish.sh [CASE…]
# Nonzero when a case fails. The temporary tree is removed afterwards.
set -uo pipefail
umask 0022
cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." || exit 1
repo=$PWD
publisher=$repo/sddm/foamy-lock-login-screen
# The bundled helper for this machine (bin/x86_64 or bin/aarch64).
helper=$repo/bin/$(uname -m)/foamy-lock-helper
for tool in jq flock setpriv sha256sum python3 "$helper"; do
  command -v "$tool" >/dev/null || {
    echo "login-screen-publish.sh: $tool is missing" >&2
    exit 1
  }
done
tmp=$(mktemp -d "${TMPDIR:-/tmp}/foamy-publish-XXXXXX") || exit 1
tmp=$(realpath -e -- "$tmp")
# A case may leave a read-only folder behind; make it removable first.
trap 'chmod -R u+rwX -- "$tmp" 2>/dev/null; rm -rf -- "$tmp"' EXIT

marker='# Foamy Lock login screen (foamy-lock-login-screen)'
legacy_dropin="$marker
[Theme]
Current=foamy-lock
ThemeDir=/usr/share/sddm/themes"

expected_dropin=$(cat "$repo/native/src/studio/login_screen/greetd.conf")

# Each case runs in its own subshell; `fail` ends it.
fail() {
  echo "    $*" >&2
  exit 1
}

# A fresh system root: SDDM's folders (0755, as the checks need), SDDM as
# the display manager (for status), and the user's runtime folder.
legacy_root() {
  root=$tmp/$1
  mkdir -p "$root/var/lib"
  themes=$root/usr/share/sddm/themes
  confd=$root/etc/sddm.conf.d
  theme=$themes/foamy-lock
  dropin=$confd/99-zz-foamy-lock.conf
  runtime=$root/run/user/$EUID
  mkdir -p -- "$themes" "$confd" "$runtime" "$root/etc/systemd/system" "$root/usr/bin" "$root/cache"
  chmod 0755 -- "$root" "$root/usr" "$root/usr/share" "$root/usr/share/sddm" "$themes" "$root/etc" "$confd"
  chmod 0700 -- "$runtime"
  ln -s /usr/lib/systemd/system/sddm.service "$root/etc/systemd/system/display-manager.service"
  printf '#!/bin/sh\nexit 0\n' >"$root/usr/bin/sddm-greeter-qt6"
  chmod 0755 -- "$root/usr/bin/sddm-greeter-qt6"
}

new_root() {
  root=$tmp/$1
  themes=$root/var/lib
  theme=$themes/foamy-lock
  confd=$root/etc/systemd/system/greetd.service.d
  dropin=$confd/99-zz-foamy-lock.conf
  runtime=$root/run/user/$EUID
  local name ui=$root/usr/share/omarchy/default/splash/ui
  mkdir -p -- "$themes" "$confd" "$runtime" "$ui" "$root/etc/greetd" "$root/cache"
  while read -r _ name; do
    cp -- "$repo/tests/greeter/omarchy-4.6.0/$name.fixture" "$ui/$name"
  done <"$repo/native/upstream.sha256"
  ln -s /usr/lib/systemd/system/greetd.service "$root/etc/systemd/system/display-manager.service"
  printf '%s\n' '[default_session]' 'command = "/usr/share/omarchy/default/splash/greeter tester"' >"$root/etc/greetd/config.toml"
  chmod 0700 -- "$runtime"
}

colors=$(jq -cn '["background", "foreground", "accent", "muted", "urgent",
  "lockBackground", "lockBorder", "lockBorderError", "lockPlaceholder",
  "lockSelection", "lockText", "lockTextError", "popupsBackground",
  "popupsBorder", "popupsText", "warning", "success", "error", "info"]
  | map({(.): "#1a2b3c"}) | add')

# A staging folder from the real helper; $1 is a jq filter on the request.
# Sets stage_dir and stage_hash.
stage() {
  local avatar=$root/cache/omarchy/foamy.lock/avatar.png request reply
  mkdir -p -- "${avatar%/*}"
  python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import png_fixture as p
sys.stdout.buffer.write(p.encode_png(bytes(range(256)) * 768))' "$repo/tests" >"$avatar"
  request=$(jq -cn --argjson colors "$colors" --arg avatar "$avatar" '{
    look: {preset: "foamy", layout: {}}, showsPicture: false,
    timeFormat: "24h", showUserInfo: true, language: "nb",
    formatLocale: "nb-NO", rightToLeft: false, colors: $colors,
    lockThemed: ["lockText"], background: null, avatar: $avatar}' | jq -c "${1:-.}")
  reply=$(FOAMY_LOCK_PLUGIN_DIR=$repo XDG_RUNTIME_DIR=$runtime XDG_CACHE_HOME=$root/cache \
    "$helper" studio login-screen stage <<<"$request")
  jq -e .ok <<<"$reply" >/dev/null || fail "stage failed: $reply"
  stage_dir=$(jq -r .dir <<<"$reply")
  stage_hash=$(jq -r .hash <<<"$reply")
}

# A staging folder made by hand from name=text pairs, with a valid manifest
# (stage's hash rule). Sets stage_dir.
hand_stage() {
  local pair name text lines="plugin 9.9.9"$'\n' entries=() size sha
  stage_dir=$runtime/foamy-lock/login-screen/stage-hand0001
  mkdir -p -- "$stage_dir"
  for pair in "$@"; do
    name=${pair%%=*} text=${pair#*=}
    mkdir -p -- "$(dirname -- "$stage_dir/$name")"
    printf '%s' "$text" >"$stage_dir/$name"
    size=$(stat -c %s -- "$stage_dir/$name")
    sha=$(sha256sum -- "$stage_dir/$name")
    sha=${sha%% *}
    lines+="$name $size $sha"$'\n'
    entries+=("$(jq -cn --arg n "$name" --argjson s "$size" --arg h "$sha" '{name: $n, size: $s, sha256: $h}')")
  done
  local hash
  hash=$(printf '%s' "$lines" | sha256sum)
  printf '%s\n' "${entries[@]}" | jq -cs --arg hash "${hash%% *}" \
    '{version: 1, plugin: "9.9.9", hash: $hash, files: .}' >"$stage_dir/manifest.json"
}

# Sets out and rc. Never without a test root: the publisher would ask
# pkexec for the real system.
publish() {
  [[ ${root-} == "$tmp"/?* ]] || fail "no test root"
  out=$(FOAMY_LOCK_PUBLISH_ROOT=$root "$publisher" "$@" 2>"$tmp/stderr")
  rc=$?
}

# `ok`, or the error code the reply must carry, with exit 0 or 1 and one
# JSON line; $2, when given, must appear in the error text.
expect() {
  local lines
  lines=$(printf '%s\n' "$out" | wc -l)
  ((lines == 1)) || fail "expected one line, got: $out"
  if [[ $1 == ok || $1 == ok-leftovers ]]; then
    ((rc == 0)) || fail "exit $rc, reply $out ($(cat "$tmp/stderr"))"
    local want='{"ok": true}'
    [[ $1 == ok ]] || want='{"ok": true, "leftovers": true}'
    jq -e --argjson want "$want" '. == $want' <<<"$out" >/dev/null || fail "reply $out"
  else
    ((rc == 1)) || fail "exit $rc, expected 1; reply $out"
    jq -e --arg code "$1" '.ok == false and .code == $code and (.error | type) == "string"' \
      <<<"$out" >/dev/null || fail "expected $1, got $out"
    if [[ -n ${2-} ]]; then
      jq -e --arg text "$2" '.error | contains($text)' <<<"$out" >/dev/null \
        || fail "expected the error to mention \"$2\", got $out"
    fi
  fi
}

# Every path under usr and etc with its type, mode, inode and content hash.
# The inode tells a put-back original from a copy with the same text.
system_state() {
  (
    cd "$root" || exit 1
    find usr etc var/lib -printf '%p %y %m %i %l\n' | sort
    find usr etc var/lib -type f -exec sha256sum -- {} + | sort
  )
}

status() {
  FOAMY_LOCK_SYSTEM_ROOT=$root "$helper" studio login-screen status
}

# Folders 0755, files 0644, nothing else, no symlinks.
expect_modes() {
  local bad
  bad=$(find "$theme" \( -type d ! -perm 0755 \) -o \( -type f ! -path "$theme/greeter-bin/quickshell" ! -perm 0644 \) -o \( ! -type d ! -type f \))
  [[ -z $bad ]] || fail "wrong modes or types: $bad"
}

expect_no_leftovers() {
  local left
  left=$(find "$themes" "$confd" -mindepth 1 -maxdepth 1 -name '.*')
  [[ -z $left ]] || fail "left behind: $left"
}

# The installed manifest: stage's, plus theme.conf; status reads it as
# installed with stage's hash.
expect_installed() {
  local reply
  jq -e --slurpfile staged "$stage_dir/manifest.json" '
    .version == 1 and .hash == $staged[0].hash and .plugin == $staged[0].plugin
    and .files[:($staged[0].files|length)] == $staged[0].files and any(.files[]; .name == "Logo.qml")' \
    "$theme/manifest.json" >/dev/null || fail "installed manifest.json: $(cat "$theme/manifest.json")"
  reply=$(status)
  jq -e --arg hash "$1" '.state == "installed" and .installed.hash == $hash' <<<"$reply" >/dev/null \
    || fail "status: $reply"
}

case_good_publish() {
  new_root good
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  [[ $(cat "$dropin") == "$expected_dropin" ]] || fail "drop-in: $(cat "$dropin")"
  [[ $(stat -c %a -- "$dropin") == 644 ]] || fail "drop-in mode $(stat -c %a -- "$dropin")"
  cmp -s -- "$stage_dir/avatar.png" "$theme/avatar.png" || fail "avatar.png differs"
  cmp -s -- "$stage_dir/Scene.qml" "$theme/Scene.qml" || fail "Scene.qml differs"
  expect_modes
  expect_installed "$stage_hash"
  expect_no_leftovers
}

case_sddm_copy_removed() {
  legacy_root sddm-copy
  stage
  publish publish "$stage_dir"
  expect INVALID_ARGUMENT
  publish publish-greetd "$stage_dir"
  expect INVALID_REQUEST
  [[ ! -e $theme && ! -e $dropin ]] || fail "created an SDDM theme"
}

case_second_publish_replaces() {
  new_root second
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  stage '.timeFormat = "12h"'
  local second=$stage_hash
  publish publish-greetd "$stage_dir"
  expect ok
  jq -e '.timeFormat == "12h"' "$theme/snapshot.json" >/dev/null || fail "the first look is still there"
  expect_installed "$second"
  expect_no_leftovers
}

case_missing_config_folder() {
  new_root noconfd
  rmdir -- "$confd"
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  [[ $(stat -c %a -- "$confd") == 755 ]] || fail "sddm.conf.d mode $(stat -c %a -- "$confd")"
  [[ $(cat "$dropin") == "$expected_dropin" ]] || fail "drop-in: $(cat "$dropin")"
}

# The helper's largest background, the largest picture stage gets: for a
# 3840 x 2160 screen, a stored (uncompressed) RGB PNG of 24,887,323 bytes.
# The publisher's own size caps must let it through.
case_largest_background() {
  new_root largest
  local picture
  picture=$root/cache/omarchy/foamy.lock/background/$(printf 'ab%.0s' {1..32}).png
  mkdir -p -- "${picture%/*}"
  python3 -I -c 'import struct, sys, zlib
width, height = 3840, 2160
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
rows = (b"\0" + bytes(range(256)) * (width * 3 // 256)) * height
sys.stdout.buffer.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    + chunk(b"IDAT", zlib.compress(rows, 0)) + chunk(b"IEND", b""))' >"$picture"
  # Not smaller than the helper's own (Python's stored blocks add 5 bytes).
  (($(stat -c %s -- "$picture") >= 24887323)) || fail "the picture is only $(stat -c %s -- "$picture") bytes"
  # Through the environment: the path may hold any character.
  export FOAMY_TEST_PICTURE=$picture
  stage '.showsPicture = true | .look.background = {source: "picture", path: "/p/x.png"} | .background = env.FOAMY_TEST_PICTURE'
  publish publish-greetd "$stage_dir"
  expect ok
  cmp -s -- "$picture" "$theme/background.png" || fail "background.png differs"
  expect_installed "$stage_hash"
  expect_no_leftovers
}

# What a run killed hard left behind goes on the next run.
case_leftovers_removed() {
  new_root leftovers
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  # Provably ours: a complete earlier theme, a drop-in cut short, an empty
  # temporary drop-in.
  cp -a -- "$theme" "$themes/.foamy-lock.old-def456"
  printf '%s' "${expected_dropin:0:12}" >"$confd/.99-zz-foamy-lock.conf.Xy12Ab"
  : >"$confd/.99-zz-foamy-lock.conf.Qw34Er"
  cp -- "$dropin" "$confd/.99-zz-foamy-lock.conf.old-Ab12Cd"
  : >"$confd/.99-zz-foamy-lock.conf.old-Qw34Er"
  head -c 12 -- "$dropin" >"$confd/.99-zz-foamy-lock.conf.old-Zz12Ab"
  # Not provably ours: kept. An admin's backup under a matching name, a
  # folder that isn't a complete theme, another hidden folder.
  printf '[Theme]\nCurrent=breeze\n' >"$confd/.99-zz-foamy-lock.conf.backup"
  mkdir -p -- "$themes/.foamy-lock.new-abc123/elements" "$themes/.other"
  stage '.timeFormat = "12h"'
  publish publish-greetd "$stage_dir"
  expect ok
  [[ -f $confd/.99-zz-foamy-lock.conf.old-Qw34Er && ! -s $confd/.99-zz-foamy-lock.conf.old-Qw34Er ]] || fail "lost an empty edited backup"
  cmp -s -- "$confd/.99-zz-foamy-lock.conf.old-Zz12Ab" <(head -c 12 -- "$dropin") || fail "lost a shortened backup"
  local left
  left=$(find "$themes" "$confd" -mindepth 1 -maxdepth 1 -name '.*' | sort | tr '\n' ' ')
  [[ $left == "$confd/.99-zz-foamy-lock.conf.backup $confd/.99-zz-foamy-lock.conf.old-Qw34Er $confd/.99-zz-foamy-lock.conf.old-Zz12Ab $themes/.foamy-lock.new-abc123 $themes/.other " ]] \
    || fail "left behind or removed: $left"
}

case_restore() {
  new_root restore
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  publish restore-greetd
  expect ok
  [[ ! -e $theme && ! -e $dropin ]] || fail "restore left the theme or drop-in"
  expect_no_leftovers
  jq -e '.state == "not-installed"' <<<"$(status)" >/dev/null || fail "status: $(status)"
  # Nothing there is fine too.
  publish restore-greetd
  expect ok
}

# A switch to greetd can leave only the old SDDM drop-in on disk.
case_restore_without_sddm() {
  legacy_root restore-without-sddm
  stage
  ln -sfn /usr/lib/systemd/system/greetd.service "$root/etc/systemd/system/display-manager.service"
  rmdir -- "$themes" "${themes%/*}"
  printf '%s\n' "$legacy_dropin" >"$dropin"
  jq -e '.reason == "greetd" and .managed == {"theme": false, "dropin": true}' <<<"$(status)" >/dev/null \
    || fail "status did not offer the remaining drop-in for restore"
  local before
  before=$(system_state)
  at_pause() {
    # A concurrent copy after SDDM is installed again must wait for restore.
    mkdir -p -- "$themes"
    publish restore
    expect BUSY
    rmdir -- "$themes" "${themes%/*}"
  }
  publish_term_at restore-dropin restore
  expect TIMEOUT
  [[ $(system_state) == "$before" ]] || fail "interrupted restore changed the old drop-in"

  ln -s "$root/missing-sddm" "${themes%/*}"
  publish restore
  expect IO
  [[ -L ${themes%/*} && -f $dropin ]] || fail "restore changed a path with a symlink ancestor"
  unlink -- "${themes%/*}"

  printf '# edited\n' >>"$dropin"
  before=$(system_state)
  publish restore
  expect NOT_OURS
  [[ $(system_state) == "$before" ]] || fail "restore changed an edited drop-in"

  printf '%s\n' "$legacy_dropin" >"$dropin"
  local backup="$confd/.99-zz-foamy-lock.conf.old-Ab12Cd"
  head -c 10 -- "$dropin" >"$backup"
  publish restore
  expect ok
  [[ ! -e $dropin && ! -e ${themes%/*} ]] || fail "drop-in remains or SDDM folders recreated"
  cmp -s -- "$backup" <(printf '%.10s' "$legacy_dropin") || fail "greetd cleanup lost an edited backup"
  jq -e '.reason == "greetd" and .managed == {"theme": false, "dropin": false}' <<<"$(status)" >/dev/null \
    || fail "status after restore: $(status)"
  [[ -z $(find "$confd" -mindepth 1 ! -path "$backup" -print -quit) ]] || fail "restore left temporary files"
  publish restore
  expect ok
}

# A symlink is read with the user's rights: one to a file with the listed
# content is copied as a plain file; one to other content or to a file the
# user can't read is refused.
case_symlink_same_content() {
  new_root symlink-same
  stage
  cp -- "$stage_dir/LICENSE" "$root/elsewhere"
  rm -- "$stage_dir/LICENSE"
  ln -s -- "$root/elsewhere" "$stage_dir/LICENSE"
  publish publish-greetd "$stage_dir"
  expect ok
  [[ -f $theme/LICENSE && ! -L $theme/LICENSE ]] || fail "LICENSE isn't a plain file"
}

case_symlink_other_content() {
  new_root symlink-other
  stage
  printf 'other\n' >"$root/elsewhere"
  rm -- "$stage_dir/LICENSE"
  ln -s -- "$root/elsewhere" "$stage_dir/LICENSE"
  publish publish-greetd "$stage_dir"
  expect INVALID_STAGE LICENSE
  [[ ! -e $theme ]] || fail "a theme was published"
  expect_no_leftovers
}

case_symlink_unreadable() {
  new_root symlink-unreadable
  stage
  cp -- "$stage_dir/LICENSE" "$root/secret"
  chmod 0000 -- "$root/secret"
  rm -- "$stage_dir/LICENSE"
  ln -s -- "$root/secret" "$stage_dir/LICENSE"
  publish publish-greetd "$stage_dir"
  expect INVALID_STAGE "cannot read LICENSE"
  expect_no_leftovers
}

# A staged file that doesn't match manifest.json; the previous theme stays.
case_file_mismatch() {
  local how
  for how in longer same-size; do
    new_root "mismatch-$how"
    stage
    publish publish-greetd "$stage_dir"
    expect ok
    local before
    before=$(system_state)
    stage '.timeFormat = "12h"'
    if [[ $how == longer ]]; then
      printf 'x' >>"$stage_dir/Scene.qml"
      publish publish-greetd "$stage_dir"
      expect INVALID_STAGE "Scene.qml in the staging folder doesn't match its size"
    else
      local size
      size=$(stat -c %s -- "$stage_dir/Scene.qml")
      head -c "$size" /dev/zero >"$stage_dir/Scene.qml"
      publish publish-greetd "$stage_dir"
      expect INVALID_STAGE "Scene.qml in the staging folder doesn't match its sha256"
    fi
    [[ $(system_state) == "$before" ]] || fail "$how: the previous theme changed"
  done
}

# Each row: a jq edit of stage's manifest.json, and a word of the error.
bad_manifests=(
  '.extra = 1|unknown key'
  '.files[0].extra = 1|files[0] has an unknown key'
  '.files[1].name = "../x"|files[1] is not a relative path'
  '.files[1].name = "a/./b"|files[1] is not a relative path'
  '.files[1].name = "/abs"|files[1] is not a relative path'
  '.files[1].name = "a/b/c/d/e"|at most 4 levels'
  '.files[1].name = "manifest.json"|is the manifest itself'
  '.files += [range(256) | {name: "f\(.)", size: 0, sha256: ("0" * 64)}]|more than 255 files'
  '.files = [.files[0]] + [range(254) | {name: "f\(.)", size: 0, sha256: ("0" * 64)}]|more than 254 files'
  '.version = 2|unknown version'
  '.files[1].size = 1.0|files[1] has no size'
  '.files[1].size = -1|files[1] has no size'
  '.files[1].sha256 |= ascii_upcase|files[1] has no sha256'
  '.hash |= ascii_upcase|has no hash'
  '.plugin = ""|no plugin version'
  '.files += [.files[1]]|lists a file twice'
  '.files |= map(select(.name != "snapshot.json"))|does not list snapshot.json'
  '.files += [{name: "theme.conf", size: 0, sha256: ("0" * 64)}]|lists theme.conf'
  '.files += [{name: "theme.conf.user", size: 0, sha256: ("0" * 64)}]|lists theme.conf'
  '.files += [{name: "Scene.qml/x", size: 0, sha256: ("0" * 64)}]|also a folder'
  '.files[1].size = 26214401|over 25 MiB'
  '.files[0].size = 262145|snapshot.json over 256 KiB'
  '.files += [range(3) | {name: "big\(.)", size: 26214400, sha256: ("0" * 64)}]|more than 64 MiB'
  '.hash = ("0" * 64)|wrong hash'
)

case_bad_manifest() {
  new_root bad-manifest
  stage
  cp -- "$stage_dir/manifest.json" "$root/good-manifest"
  local row edit text before
  before=$(system_state)
  for row in "${bad_manifests[@]}" "not json|isn't JSON" 'two|is not one JSON value'; do
    edit=${row%|*} text=${row##*|}
    case $edit in
      'not json') printf '{"version": 1,' >"$stage_dir/manifest.json" ;;
      two) cat "$root/good-manifest" "$root/good-manifest" >"$stage_dir/manifest.json" ;;
      *) jq -c "$edit" "$root/good-manifest" >"$stage_dir/manifest.json" || fail "bad row: $edit" ;;
    esac
    publish publish-greetd "$stage_dir"
    (expect INVALID_STAGE "$text") || fail "row: $edit"
    [[ $(system_state) == "$before" ]] || fail "row $edit changed the system"
  done
  expect_no_leftovers
}

case_bad_snapshot() {
  local snapshot
  for snapshot in '{"version":2}' '[1]' '{"version":1'; do
    new_root "bad-snapshot-${#snapshot}"
    stage
    printf '%s' "$snapshot" >"$stage_dir/snapshot.json"
    python3 -I - "$stage_dir" <<'PYTHON'
from pathlib import Path
import hashlib, json, sys
root = Path(sys.argv[1])
path = root / "manifest.json"
manifest = json.loads(path.read_bytes())
entry = next(f for f in manifest["files"] if f["name"] == "snapshot.json")
data = (root / entry["name"]).read_bytes()
entry.update(size=len(data), sha256=hashlib.sha256(data).hexdigest())
lines = [f"plugin {manifest['plugin']}"] + ["{name} {size} {sha256}".format(**f) for f in manifest["files"]]
manifest["hash"] = hashlib.sha256(("\n".join(lines) + "\n").encode()).hexdigest()
path.write_text(json.dumps(manifest))
PYTHON
    publish publish-greetd "$stage_dir"
    expect INVALID_STAGE snapshot.json
    [[ ! -e $theme ]] || fail "$snapshot: a theme was published"
    expect_no_leftovers
  done
}

case_bad_arguments() {
  new_root arguments
  local args words
  for args in '' 'publish' 'restore extra' 'copy x' "publish $runtime/a $runtime/b"; do
    read -r -a words <<<"$args"
    publish "${words[@]}"
    (expect INVALID_ARGUMENT) || fail "arguments: '$args'"
  done
  local path base=$runtime/foamy-lock/login-screen
  mkdir -p -- "$base/stage-abcdefgh"
  for path in /tmp/stage-abcdefgh "$base/stage-ABCDEFGH" "$base/stage-abc" \
    "$base/stage-abcdefgh/../stage-abcdefgh" "$base/stage-abcdefgh/" \
    "$root/run/user/$((EUID + 1))/foamy-lock/login-screen/stage-abcdefgh" \
    "$base/other-abcdefgh" "stage-abcdefgh"; do
    publish publish-greetd "$path"
    (expect INVALID_STAGE "studio login-screen stage") || fail "path: $path"
  done
}

# A folder or drop-in by the same name that isn't ours: refused, untouched.
# The installed-* ones change what a publish installed.
foreign_cases=(installed-receipt-edited folder-other-manifest installed-writable folder-file folder-manifest folder-symlink folder-is-file dropin-foreign dropin-symlink
  installed-edited installed-added-file installed-added-folder installed-symlink-file
  installed-symlink-folder installed-dropin-edited)

make_foreign() {
  case $1 in
    folder-other-manifest)
      mkdir -p -- "$theme"
      jq '.files = []' "$stage_dir/manifest.json" >"$theme/manifest.json"
      ;;
    installed-receipt-edited) printf x >>"$theme/.foamy-lock-greetd-v1" ;;
    installed-writable) chmod g+w "$theme/elements" ;;
    folder-file) mkdir -p -- "$theme" && echo x >"$theme/Scene.qml" ;;
    folder-manifest) mkdir -p -- "$theme" && echo '{"version": 1}' >"$theme/manifest.json" ;;
    folder-symlink) mkdir -p -- "$root/real" && ln -s -- "$root/real" "$theme" ;;
    folder-is-file) echo x >"$theme" ;;
    dropin-foreign) printf '[Theme]\nCurrent=foamy-lock\n' >"$dropin" ;;
    dropin-symlink) printf '%s\n' "$marker" >"$root/real-dropin" && ln -s -- "$root/real-dropin" "$dropin" ;;
    # Same size, other content: only the SHA-256 tells.
    installed-edited) printf 'X' | dd of="$theme/Scene.qml" conv=notrunc status=none ;;
    installed-added-file) echo x >"$theme/extra.qml" ;;
    installed-added-folder) mkdir -- "$theme/extra" ;;
    # A link to identical content, its target path as long as the file (a
    # link's own size): only the no-symlink rule tells.
    installed-symlink-file)
      local target size
      size=$(stat -c %s -- "$theme/LICENSE")
      target=$root/l/$(python3 -I -c 'import sys
rest, parts = int(sys.argv[1]), []
while rest > 201:
    parts.append("a" * 200)
    rest -= 201
print("/".join(parts + ["a" * rest]))' $((size - ${#root} - 3)))
      mkdir -p -- "${target%/*}"
      cp -- "$theme/LICENSE" "$target"
      ln -sf -- "$target" "$theme/LICENSE"
      (($(stat -c %s -- "$theme/LICENSE") == size)) || fail "the link isn't $size bytes"
      ;;
    installed-symlink-folder)
      cp -a -- "$theme/elements" "$root/real-elements"
      rm -rf -- "$theme/elements"
      ln -s -- "$root/real-elements" "$theme/elements"
      ;;
    installed-dropin-edited) printf 'Current=other\n' >>"$dropin" ;;
  esac
}

case_not_ours() {
  local name before mode
  for name in "${foreign_cases[@]}"; do
    for mode in publish restore; do
      new_root "foreign-$name-$mode"
      stage
      # Restore must not remove our half either when the other is foreign.
      if [[ $name == installed-* || ($name == dropin-* && $mode == restore) ]]; then
        publish publish-greetd "$stage_dir"
        expect ok
        [[ $name == installed-* ]] || rm -f -- "$dropin"
      fi
      make_foreign "$name"
      before=$(system_state)
      if [[ $mode == publish ]]; then
        publish publish-greetd "$stage_dir"
      else
        publish restore-greetd
      fi
      (expect NOT_OURS) || fail "$name, $mode"
      [[ $(system_state) == "$before" ]] || fail "$name, $mode: changed the system"
    done
  done
}

# The drop-in can't be written after the new theme is in place: the
# previous theme and drop-in are put back.
case_failure_after_swap() {
  new_root middle
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  local before
  before=$(system_state)
  stage '.timeFormat = "12h"'
  chmod 0555 -- "$confd"
  publish publish-greetd "$stage_dir"
  chmod 0755 -- "$confd"
  expect IO "cannot write"
  [[ $(system_state) == "$before" ]] || fail "the previous theme changed"
  expect_no_leftovers
}

# Restore can't move the theme folder (mktemp fails in a read-only themes
# folder) after it moved the drop-in aside: the drop-in goes back.
case_restore_rollback() {
  new_root restore-rollback
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  local before
  before=$(system_state)
  chmod 0555 -- "$themes"
  publish restore-greetd
  chmod 0755 -- "$themes"
  expect IO "cannot remove $theme"
  [[ $(system_state) == "$before" ]] || fail "the drop-in or theme changed"
  expect_no_leftovers
}

# Restore moved both aside but can't delete the theme: the login screen is
# restored (ok, with leftovers); the next run clears the hidden leftover.
case_restore_leftover() {
  new_root restore-leftover
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  chmod 0555 -- "$theme/elements"
  publish restore-greetd
  expect ok-leftovers
  [[ ! -e $theme && ! -e $dropin ]] || fail "restore left the theme or drop-in in place"
  chmod -R u+w -- "$themes"
  publish restore-greetd
  expect ok
  # The half-deleted folder can't be proven ours any more, so it stays,
  # hidden; nothing else is left.
  local left
  left=$(find "$themes" "$confd" -mindepth 1 -maxdepth 1 -name '.*')
  [[ $left == "$themes"/.foamy-lock.old-?????? ]] || fail "left behind: $left"
}

# An earlier publisher killed between moving the theme aside and placing the
# new one: the drop-in is there, the folder isn't, and only a hidden folder
# holds the theme. The next run puts the complete one back (not the
# incomplete one) before it clears leftovers, even when it then fails.
case_interrupted_recovered() {
  new_root interrupted
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  local first=$stage_hash before
  before=$(system_state)
  cp -a -- "$theme" "$themes/.foamy-lock.old-aaaaaa"
  rm -- "$themes/.foamy-lock.old-aaaaaa/LICENSE"
  mv -T -- "$theme" "$themes/.foamy-lock.new-bbbbbb"
  stage '.timeFormat = "12h"'
  printf 'x' >>"$stage_dir/Scene.qml"
  publish publish-greetd "$stage_dir"
  expect INVALID_STAGE "Scene.qml"
  # The incomplete copy isn't provably ours: kept, hidden.
  [[ -d $themes/.foamy-lock.old-aaaaaa ]] || fail "removed a folder that isn't provably ours"
  rm -rf -- "$themes/.foamy-lock.old-aaaaaa"
  [[ $(system_state) == "$before" ]] || fail "the theme wasn't put back as it was"
  expect_no_leftovers
  jq -e --arg hash "$first" '.state == "installed" and .installed.hash == $hash' <<<"$(status)" >/dev/null \
    || fail "status: $(status)"
}

# The root side's deadline stops a run that hangs (a FIFO in the staging
# folder, read for up to 20 s otherwise): TIMEOUT within the deadline, the
# previous theme intact.
case_deadline() {
  new_root deadline
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  local before start
  before=$(system_state)
  stage '.timeFormat = "12h"'
  rm -- "$stage_dir/Scene.qml"
  mkfifo -- "$stage_dir/Scene.qml"
  start=$SECONDS
  FOAMY_LOCK_PUBLISH_DEADLINE=2 publish publish-greetd "$stage_dir"
  expect TIMEOUT "took too long"
  ((SECONDS - start < 10)) || fail "took $((SECONDS - start)) s"
  [[ $(system_state) == "$before" ]] || fail "the previous theme changed"
  expect_no_leftovers
}

# Like publish, with the transaction paused at the test-only point $1
# (FOAMY_LOCK_PUBLISH_PAUSE): once the transaction says through the FIFO
# $root/pause that it is there, the root side's timeout gets SIGTERM, as on
# its deadline (it sends it on to its whole process group), and only then
# may the transaction go on. Sets out and rc.
publish_term_at() {
  local point=$1 pid fd here
  shift
  [[ ${root-} == "$tmp"/?* ]] || fail "no test root"
  mkfifo -- "$root/pause"
  # Read and write, so neither side's open of the FIFO blocks, even when the
  # transaction stops before it waits.
  exec {fd}<>"$root/pause"
  FOAMY_LOCK_PUBLISH_ROOT=$root FOAMY_LOCK_PUBLISH_PAUSE=$point FOAMY_LOCK_PUBLISH_DEADLINE=60 \
    "$publisher" "$@" >"$tmp/out" 2>"$tmp/stderr" {fd}<&- &
  # The publisher execs the root side's timeout, so this is its pid.
  pid=$!
  here=
  read -r -t 30 here <&"$fd" || :
  if [[ $here != "$point" ]]; then
    kill -KILL "$pid" 2>/dev/null
    wait "$pid"
    exec {fd}>&-
    fail "the transaction didn't reach $point: $(cat "$tmp/out") $(cat "$tmp/stderr")"
  fi
  # A case can change the system at the pause first, in its own at_pause
  # (cases run in subshells, so it never leaks into another).
  if declare -F at_pause >/dev/null; then
    at_pause
  fi
  kill -TERM "$pid"
  printf 'go\n' >&"$fd"
  wait "$pid"
  rc=$?
  exec {fd}>&-
  rm -f -- "$root/pause"
  out=$(cat "$tmp/out")
}

# SIGTERM right after each rename, before the transaction has noted it: the
# run answers TIMEOUT and the system is as it was before the run, the
# previous theme folder and drop-in themselves (not copies) back in place.
# Each row: command, pause point, and what is installed before the run.
term_rows=(
  'publish publish-place none'
  'publish publish-dropin none'
  'publish publish-exchange installed'
  'publish publish-dropin installed'
  'restore restore-dropin installed'
  'restore restore-theme installed'
)

case_term_after_rename() {
  local row mode point before args failed=0
  for row in "${term_rows[@]}"; do
    read -r mode point before <<<"$row"
    (
      new_root "term-$mode-$point-$before"
      stage
      if [[ $before == installed ]]; then
        publish publish-greetd "$stage_dir"
        expect ok
        stage '.timeFormat = "12h"'
      fi
      local state
      state=$(system_state)
      args=("$mode-greetd")
      [[ $mode == restore ]] || args+=("$stage_dir")
      publish_term_at "$point" "${args[@]}"
      expect TIMEOUT "took too long"
      [[ $(system_state) == "$state" ]] \
        || fail "the system isn't as it was; first differences:" \
          "$(diff <(echo "$state") <(system_state) | grep -v '^[<>] [0-9a-f]\{64\} ' | head -n 6)"
      expect_no_leftovers
    ) || {
      echo "    row: $row" >&2
      failed=1
    }
  done
  ((failed == 0))
}

# A publish of a second look whose rollback can't exchange the theme back
# (the themes folder became read-only after the exchange). Sets first (the
# previous look's hash) and kept (the one hidden folder left, which holds
# it).
fail_rollback_exchange() {
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  first=$stage_hash
  stage '.timeFormat = "12h"'
  at_pause() { chmod 0555 -- "$themes"; }
  publish_term_at publish-exchange publish-greetd "$stage_dir"
  chmod 0755 -- "$themes"
  kept=$(find "$themes" -mindepth 1 -maxdepth 1 -name '.foamy-lock.*' -print -quit)
}

# The previous theme stays in its rescue folder instead of being deleted,
# and the answer says the rollback failed, not only why the run stopped.
case_rollback_exchange_fails() {
  new_root rollback-exchange
  local first kept
  fail_rollback_exchange
  expect ROLLBACK_FAILED "took too long"
  [[ -n $kept && -f $kept/manifest.json ]] || fail "the previous theme was deleted"
  [[ $kept == "$themes"/.foamy-lock.rescue-?????? ]] || fail "kept under a name the sweep matches: $kept"
  jq -e --arg hash "$first" '.hash == $hash' "$kept/manifest.json" >/dev/null \
    || fail "the hidden folder isn't the previous theme"
  jq -e --arg text "$theme couldn't be put back (the previous theme is kept in $kept)" \
    '.error | contains("(TIMEOUT)") and contains($text)' <<<"$out" >/dev/null \
    || fail "the error doesn't name both failures: $out"
}

# Later runs never sweep the rescue folder: one that fails keeps it while
# the theme folder is there, and one without the theme folder puts it back.
case_rescue_kept() {
  new_root rescue
  local first kept
  fail_rollback_exchange
  [[ -n $kept ]] || fail "no rescue folder"
  stage '.timeFormat = "24h"'
  printf 'x' >>"$stage_dir/Scene.qml"
  publish publish-greetd "$stage_dir"
  expect INVALID_STAGE "Scene.qml"
  [[ -d $kept ]] || fail "a later run removed the rescue folder"
  jq -e --arg hash "$first" '.hash == $hash' "$kept/manifest.json" >/dev/null \
    || fail "the rescue folder changed"
  rm -rf -- "$theme"
  publish publish-greetd "$stage_dir"
  expect INVALID_STAGE "Scene.qml"
  [[ ! -e $kept ]] || fail "the rescue folder wasn't put back"
  jq -e --arg hash "$first" '.state == "installed" and .installed.hash == $hash' <<<"$(status)" >/dev/null \
    || fail "status: $(status)"
  expect_no_leftovers
}

# Restore moved both aside, then can't put either back (both folders
# became read-only): the theme stays in its rescue folder, which a later
# run doesn't sweep although no drop-in selects it any more.
case_restore_rollback_fails() {
  new_root restore-rescue
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  local first=$stage_hash kept
  at_pause() { chmod 0555 -- "$themes" "$confd"; }
  publish_term_at restore-theme restore-greetd
  chmod 0755 -- "$themes" "$confd"
  expect ROLLBACK_FAILED "took too long"
  kept=$(find "$themes" -mindepth 1 -maxdepth 1 -name '.foamy-lock.*' -print -quit)
  [[ $kept == "$themes"/.foamy-lock.rescue-?????? && -f $kept/manifest.json ]] \
    || fail "the theme isn't kept in a rescue folder: $kept"
  jq -e --arg text "$theme couldn't be put back (it is kept in $kept)" '.error | contains($text)' <<<"$out" >/dev/null \
    || fail "the error doesn't name the theme: $out"
  [[ ! -e $theme && ! -e $dropin ]] || fail "the theme or drop-in is back"
  stage '.timeFormat = "12h"'
  printf 'x' >>"$stage_dir/Scene.qml"
  publish publish-greetd "$stage_dir"
  expect INVALID_STAGE "Scene.qml"
  [[ -d $kept ]] || fail "a later run removed the rescue folder"
  jq -e --arg hash "$first" '.hash == $hash' "$kept/manifest.json" >/dev/null || fail "the rescue folder changed"
}

case_package_compatibility() {
  new_root compatibility
  status | jq -e '.supported and .state == "not-installed"' >/dev/null || fail "supported release was not recognized"
  local name ui=$root/usr/share/omarchy/default/splash/ui
  while read -r _ name; do
    mv -- "$ui/$name" "$ui/$name.bak"
    printf 'package replacement' >"$ui/$name"
    status | jq -e '.reason == "greetd" and .state == "unavailable"' >/dev/null || fail "accepted changed $name"
    mv -f -- "$ui/$name.bak" "$ui/$name"
  done <"$repo/native/upstream.sha256"
}

case_inactive_greetd() {
  new_root inactive-greetd
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  local alias=$root/etc/systemd/system/display-manager.service manager
  for manager in sddm.service other.service disabled; do
    rm -f -- "$alias"
    if [[ $manager != disabled ]]; then
      ln -s "/usr/lib/systemd/system/$manager" "$alias"
    fi
    status | jq -e '.backend == "greetd" and .supported == false and .managed.theme and .managed.dropin' >/dev/null \
      || fail "Studio lost the removal action with $manager"
  done
  publish restore-greetd
  expect ok
  [[ ! -e $theme && ! -e $dropin ]] || fail "inactive scene left behind"
  local legacy=$root/etc/sddm.conf.d/99-zz-foamy-lock.conf
  mkdir -p -- "${legacy%/*}"
  printf '%s\n' "$legacy_dropin" >"$legacy"
  for manager in disabled other.service sddm.service; do
    rm -f -- "$alias"
    [[ $manager == disabled ]] || ln -s "/usr/lib/systemd/system/$manager" "$alias"
    status | jq -e '.state == "unavailable" and .managed.dropin' >/dev/null || fail "lost SDDM drop-in under $manager"
  done
  publish restore
  expect ok
  status | jq -e '.managed.dropin == false' >/dev/null || fail "removed SDDM drop-in still present"
}

case_config_compatibility() {
  new_root configured
  local config=$root/etc/greetd/config.toml logo=$root/usr/share/omarchy/default/splash/ui/Logo.qml
  sed -i 's/greeter tester/greeter first.last/' "$config"
  stage
  status | jq -e '.supported' >/dev/null || fail "valid dotted account was rejected"
  publish publish-greetd "$stage_dir"
  expect ok
  local parent=${logo%/ui/*}
  chmod g+w "$parent"
  status | jq -e '.supported == false and .managed.theme' >/dev/null || fail "offered Copy from a writable package directory"
  publish publish-greetd "$stage_dir"
  expect IO
  chmod g-w "$parent"
  for name in "$config" "$logo"; do
    mv "$name" "$name.saved"
    ln -s "$name.saved" "$name"
    status | jq -e '.supported == false and .managed.theme' >/dev/null || fail "offered Copy for linked $name"
    publish publish-greetd "$stage_dir"
    expect INVALID_REQUEST
    rm "$name"
    mv "$name.saved" "$name"
  done
}

# Opt-in release check. A source archive or shallow CI checkout may lack
# these historical Git objects. Each old release stages and publishes its
# own files, then the current publisher upgrades or restores them.
case_historical_releases() {
  local current=$repo current_helper=$helper current_publisher=$publisher rev action original
  for rev in 8e746eaa3d8c6331922176d10168927580b57bf7 \
    bc502e3dfe68a2b086ed7bc206d9d0d75897dd0e \
    5913a077434af323cc99b35408b75262ded3fafe \
    0edfb92536ede68f920133feaff117b12deeb651; do
    original=$tmp/release-$rev
    mkdir -p -- "$original"
    git -C "$current" archive "$rev" | tar -x -C "$original" || fail "missing release $rev"
    for action in remove upgrade; do
      repo=$current
      if [[ $rev == 8e746eaa3d8c6331922176d10168927580b57bf7 ]]; then
        [[ $action == remove ]] || continue
        legacy_root "$rev-$action"
      else
        new_root "$rev-$action"
      fi
      repo=$original
      helper=$repo/bin/$(uname -m)/foamy-lock-helper
      publisher=$repo/sddm/foamy-lock-login-screen
      stage
      if [[ $rev == 8e746eaa3d8c6331922176d10168927580b57bf7 ]]; then
        publish publish "$stage_dir"
      else
        publish publish-greetd "$stage_dir"
      fi
      expect ok
      repo=$current
      helper=$current_helper
      publisher=$current_publisher
      if [[ $rev == bc502e3* || $rev == 5913a07* ]]; then
        local edited sha
        cp -- "$theme/manifest.json" "$root/original-manifest"
        for edited in Logo.qml snapshot.json; do
          cp -- "$theme/$edited" "$root/original-file"
          printf '\nlocal edit\n' >>"$theme/$edited"
          sha=$(sha256sum <"$theme/$edited")
          jq --arg name "$edited" --arg sha "${sha%% *}" --argjson size "$(stat -c %s -- "$theme/$edited")" \
            '(.files[] | select(.name == $name)) |= (.sha256 = $sha | .size = $size)' \
            "$root/original-manifest" >"$theme/manifest.json"
          if [[ $action == upgrade ]]; then
            stage
            publish publish-greetd "$stage_dir"
          else
            publish restore-greetd
          fi
          expect NOT_OURS
          [[ -f $dropin && $(sha256sum <"$theme/$edited") == "$sha" ]] || fail "lost local edit in $rev"
          cp -- "$root/original-file" "$theme/$edited"
          cp -- "$root/original-manifest" "$theme/manifest.json"
        done
      fi
      if [[ $action == upgrade ]]; then
        stage
        publish publish-greetd "$stage_dir"
        expect ok
        status | jq -e '.state == "installed"' >/dev/null || fail "upgrade from $rev not confirmed"
      fi
      if [[ $rev == 8e746eaa3d8c6331922176d10168927580b57bf7 ]]; then
        cp -- "$theme/manifest.json" "$root/original-manifest"
        jq '.hash = ("0" * 64)' "$root/original-manifest" >"$theme/manifest.json"
        publish restore
        expect NOT_OURS
        cp -- "$root/original-manifest" "$theme/manifest.json"
        printf '[General]\n' >"$theme/theme.conf.user"
        publish restore
        expect NOT_OURS
        [[ -f $theme/theme.conf.user ]] || fail "removed the administrator's SDDM override"
        rm -- "$theme/theme.conf.user"
        # An administrator re-indexed a picture this look never included.
        # Its content and the original stage hash now match the inventory.
        cp -- "$theme/avatar.png" "$theme/background.png"
        local sha
        sha=$(sha256sum <"$theme/background.png")
        jq --arg sha "${sha%% *}" --argjson size "$(stat -c %s -- "$theme/background.png")" \
          '.files |= (.[:1] + [{name:"background.png", size:$size, sha256:$sha}] + .[1:])' \
          "$root/original-manifest" >"$root/reindexed"
        sha=$(jq -j '"plugin \(.plugin)\n" + (.files[:-1] | map("\(.name) \(.size) \(.sha256)\n") | join(""))' "$root/reindexed" | sha256sum)
        jq --arg hash "${sha%% *}" '.hash = $hash' "$root/reindexed" >"$theme/manifest.json"
        publish restore
        expect NOT_OURS
        [[ -f $theme/background.png && -f $dropin ]] || fail "removed the re-indexed administrator picture or drop-in"
        rm -- "$theme/background.png"
        cp -- "$root/original-manifest" "$theme/manifest.json"
        publish restore
      else
        publish restore-greetd
      fi
      expect ok
      [[ ! -e $theme && ! -e $dropin ]] || fail "release $rev was not removed"
    done
  done
}

# Opt-in on a noexec TMPDIR, for example a private tmpfs in the test VM.
case_noexec() {
  new_root noexec
  [[ ,$(findmnt -n -o VFS-OPTIONS -T "$themes"), == *,noexec,* ]] || fail "use a noexec TMPDIR"
  status | jq -e '.state == "unavailable" and .reason == "greetd"' >/dev/null || fail "offered Copy on noexec"
  stage
  publish publish-greetd "$stage_dir"
  expect INVALID_REQUEST
  [[ ! -e $theme && ! -e $dropin ]] || fail "installed a launcher that cannot run"
}

case_legacy_theme_restore() {
  legacy_root legacy-theme
  hand_stage 'Main.qml=Item {}' 'metadata.desktop=[SddmGreeterTheme]' 'snapshot.json={"version":1}' 'theme.conf=[General]'
  mkdir -p "$theme"
  cp -a -- "$stage_dir/." "$theme/"
  printf '%s\n' "$legacy_dropin" >"$dropin"
  printf 'edited' >>"$theme/theme.conf"
  publish restore
  expect NOT_OURS
  [[ -f $dropin ]] || fail "removed selection despite edited SDDM theme"
  cp -- "$stage_dir/theme.conf" "$theme/theme.conf"
  publish restore
  expect NOT_OURS
  [[ -f $theme/theme.conf && -f $dropin ]] || fail "removed a foreign SDDM theme with a self-consistent manifest"
  # Even genuine old publisher output must contain a released renderer.
  # This fixture used a minimal Main.qml and a genuine metadata.desktop.
  cp -a -- "$repo/tests/greeter/legacy-sddm/." "$theme/"
  publish restore
  expect NOT_OURS
  [[ -f $theme/Main.qml && -f $dropin ]] || fail "removed a custom SDDM renderer"
}

case_indented_config() {
  new_root indented
  sed -i 's/^/  /' "$root/etc/greetd/config.toml"
  status | jq -e '.supported' >/dev/null || fail "status rejected the indented config"
  stage
  publish publish-greetd "$stage_dir"
  expect ok
}

case_greetd_layout() {
  new_root greetd
  local reply
  reply=$(FOAMY_LOCK_SYSTEM_ROOT=$root "$helper" studio login-screen status)
  jq -e '.backend == "greetd" and .supported and .state == "not-installed"' <<<"$reply" >/dev/null || fail "the stock greeter cannot be configured: $reply"
  stage
  publish publish-greetd "$stage_dir"
  expect ok
  local override=$root/etc/systemd/system/greetd.service.d/99-zz-foamy-lock.conf
  local scene=$root/var/lib/foamy-lock
  [[ -f $override && -f $scene/Scene.qml && -f $scene/snapshot.json ]] || fail "missing greetd layout"
  cmp "$repo/tests/greeter/omarchy-4.6.0/Splash.qml.fixture" "$root/usr/share/omarchy/default/splash/ui/Splash.qml" || fail "packaged view changed"
  [[ ! -e $root/etc/sddm.conf.d && ! -e $root/usr/share/sddm ]] || fail "modified SDDM"
  reply=$(FOAMY_LOCK_SYSTEM_ROOT=$root "$helper" studio login-screen status)
  jq -e --arg hash "$stage_hash" '.state == "installed" and .installed.hash == $hash' <<<"$reply" >/dev/null || fail "staged look not confirmed: $reply"
  chmod 0644 "$scene/greeter-bin/quickshell"
  status | jq -e '.state == "broken" and .managed.theme' >/dev/null || fail "non-executable launcher reported installed"
  chmod 0755 "$scene/greeter-bin/quickshell"
  # A manifest computed from a different executable scene cannot authorize it.
  hand_stage 'snapshot.json={"version":1}' 'Scene.qml=changed'
  publish publish-greetd "$stage_dir"
  expect INVALID_STAGE "reviewed bundle"
  jq -e --arg hash "$stage_hash" '.hash == $hash' "$scene/manifest.json" >/dev/null || fail "installer lost the previous scene"
  # An upgrade invalidates the field geometry contract; removal must still work.
  truncate -s 65537 "$root/usr/share/omarchy/default/splash/ui/Splash.qml"
  reply=$(status)
  jq -e '.backend == "greetd" and (.supported | not) and .state == "broken"' <<<"$reply" >/dev/null || fail "upgrade not detected: $reply"
  stage
  publish publish-greetd "$stage_dir"
  expect INVALID_REQUEST
  printf 'edited' >>"$override"
  publish restore-greetd
  expect NOT_OURS
  [[ -f $scene/snapshot.json ]] || fail "removed scene after a local edit"
  truncate -s -6 "$override"
  publish restore-greetd
  expect ok
  [[ ! -e $override && ! -e $scene ]] || fail "restore left the override or scene"
}

case_untrusted_folder() {
  new_root untrusted
  stage
  chmod 0775 -- "$themes"
  publish publish-greetd "$stage_dir"
  expect IO "not writable by others"
  [[ ! -e $theme ]] || fail "a theme was published"
}

# Another copy or restore holds the theme folder's lock, or a new stage
# holds stage.lock: BUSY after the wait, nothing changed.
case_busy() {
  local which fd before
  for which in themes stage; do
    new_root "busy-$which"
    stage
    before=$(system_state)
    if [[ $which == themes ]]; then
      exec {fd}<"$themes"
    else
      exec {fd}>"${stage_dir%/*}/stage.lock"
    fi
    flock -x "$fd"
    publish publish-greetd "$stage_dir"
    exec {fd}>&-
    expect BUSY
    [[ $(system_state) == "$before" ]] || fail "$which: changed the system"
    expect_no_leftovers
  done
}

cases=(package_compatibility config_compatibility legacy_theme_restore inactive_greetd indented_config greetd_layout good_publish sddm_copy_removed second_publish_replaces missing_config_folder largest_background
  leftovers_removed restore restore_without_sddm symlink_same_content symlink_other_content symlink_unreadable file_mismatch
  bad_manifest bad_snapshot bad_arguments not_ours failure_after_swap restore_rollback restore_leftover
  interrupted_recovered deadline term_after_rename rollback_exchange_fails rescue_kept restore_rollback_fails
  untrusted_folder busy)
(($#)) && cases=("$@")
failed=()
for name in "${cases[@]}"; do
  if ("case_$name"); then
    echo "ok   $name"
  else
    echo "FAIL $name"
    failed+=("$name")
  fi
done
echo "login-screen-publish.sh: ${#cases[@]} cases, ${#failed[@]} failed ${failed[*]}"
((${#failed[@]} == 0))
