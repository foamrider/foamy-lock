# Legacy SDDM login-screen contract

Foamy Lock now publishes to greetd. Older installations can still restore the
SDDM configuration. See the [current login-screen guide](../../README.md#login-screen)
for supported actions. The bundle and ownership details below document the
older files the staging and restore code recognizes.

## What is copied

The snapshot is plain data made at copy time. It is not live.

| Setting or element | On the login screen |
| --- | --- |
| `preset`, `layout` (zone, style, order, hidden, scale, opacity, offset, align, glass) | Yes. `screens` is dropped: the greeter's output names can differ. |
| `glass` | Yes |
| `timeFormat` | Yes |
| Date, clock, calendar | Yes |
| Password field | Yes, through `sddm.login()` |
| Account | Name and avatar, copied. See "Account" below. |
| `showUserInfo` | Yes |
| Theme colours (`Commons.Color`, `[lock]` colours) | Resolved and copied as hex values |
| Language | Copied as the language code at copy time |
| Background: theme colour, picture or wallpaper | Yes. The picture is copied, scaled down by the helper. |
| Background: animated shader presets | Yes, if the spike shows shaders work in the greeter |
| Background: video | No (open decision 2) |
| Media, artwork | No: there is no user session or MPRIS |
| Weather | No: it comes from Foamy Weather in the user session |
| Status: network, Bluetooth, volume, battery | No: there are no Quickshell services. `/sys` can't be read from greeter QML by default. |
| `system` panel | No: `/proc` can't be read from greeter QML by default |
| Fingerprint | No: SDDM gives no feedback on fingerprint progress |
| `blankAfterSec` | No: SDDM and the greeter compositor handle the display |
| `artworkHosts`, `artworkFileRoots`, `showBrowserMedia`, `showArtwork` | Never copied |

A left-out element is written as `hidden: true`, and `Layout.js` lays out
the rest as it does on the lock.

**Account.** Omarchy's greeter logs in as `userModel.lastUser`. Foamy's does
the same. It shows the copied name and avatar only when `lastUser` is the
user who copied. Otherwise it shows the name from `userModel` and the
initial. On a machine with several users, the login screen never shows one
user's picture over another user's login.

**Privacy.** The copied wallpaper, avatar and name are shown to anyone at
the login screen, and every local user can read them in `/usr/share`. The
dialog says so.

## Parts

1. **Greeter bundle**, in a new `sddm/` folder:
   - `Main.qml`: a small view on SDDM's API. It parses `config.snapshot`
     from `theme.conf` (spike result 3), lays out the elements with
     `Layout.js`, logs in with
     `sddm.login(lastUser, password, sessionIndex)`, picks the session the
     way Omarchy's theme does (the `uwsm` one) and handles
     `onLoginFailed`.
   - `metadata.desktop` with `QtVersion=6`.
   - A `kit/` folder with greeter versions of `FoamyStyle`, `FoamyPalette`,
     `FoamyI18n` and `FoamyClipboard` (same names and the properties the
     elements use), filled from the snapshot. The foamy-kit copies in the
     plugin's `kit/` stay unchanged.
   - The element files, `Layout.js` and the shaders, copied as they are.
   - Before that, `Backdrop.qml` and `PasswordElement.qml` stop importing
     `qs.Commons` and take their colours from `view` (spike result 1). The
     lock looks and behaves the same; the existing tests and a visual check
     of the lock confirm it.
2. **Helper**, new `studio login-screen` subcommands in
   `native/src/studio/login_screen/` (built in step 2; the module docs hold
   the exact contracts):
   - `status`: the checks and states above. It reports `installed` for a
     complete folder that SDDM uses, and in `managed` whether our theme
     folder and drop-in exist, whatever SDDM uses. Studio turns
     `installed` into "matches" or "out of date" by comparing
     `installed.hash` with `stage`'s hash. It
     reads every file in SDDM's config folders, whatever the suffix (a
     `.pacnew` too), as SDDM 0.21's `ConfigReader.cpp` does, in Qt's
     locale-aware order under the locale systemd gives the daemon
     (`/etc/locale.conf`). Under `nb_NO` that puts `_` before `-`, so
     `50_x.conf` comes before `50-foamy-lock.conf`. Locale rules such as
     Norwegian "aa" sorting as "å" aren't modelled.
   - `stage`: Studio sends the look the lock confirmed it applied, the
     resolved theme colours, the language, and the paths of the background
     and avatar the lock already prepared in its sandbox. The helper
     doesn't read `shell.json`, as it doesn't today. `stage` checks and
     filters them and writes `snapshot.json`, byte copies of the pictures
     and `manifest.json` into a new `0700` folder in `$XDG_RUNTIME_DIR`.
     Limits: each picture ≤ 25 MiB and ≤ 3840 × 2160, a fixed file list.
     The helper writes backgrounds as uncompressed PNGs, so 3840 × 2160 is
     24.9 MB. The lock may prepare larger ones for bigger screens; Studio
     asks the `background` kind for a copy capped at 3840 × 2160 for the
     login screen (step 5).
     The greeter bundle is added to the folder in step 3.
   - `manifest.json` (schema version 1) is the contract between `stage`,
     the publisher and `status`: `{"version": 1, "plugin", "hash", "files":
     [{"name", "size", "sha256"}]}`. `status` refuses unknown keys.
   - `stage` checks the look's shape, element names, sizes and that no
     user path is left, and nothing more. The values are `Layout.js`'s job,
     in the lock and again in the greeter. Studio sends `showsPicture`
     (computed with `Layout.js`, which knows each preset's default source).
   - For step 3: the greeter sets the background's `path` from
     `files.background` before `parseLook`, since a `picture` source needs
     one. The copied picture is already blurred, so the greeter must not
     apply the look's `blur` again.
   - For step 4: the publisher takes `stage.lock` (next to the `stage-*`
     folders) while it reads a staging folder, so a new `stage` can't
     remove the folder under it.
3. **Publisher**, `sddm/foamy-lock-login-screen` (not `bin/`, which holds
   only the verified helper binaries; not in `bundle.txt`), a bash script
   modelled on
   `omarchy-plymouth-set`:
   - It refuses to run as root, stages as the user, then runs a fixed
     privileged transaction through `pkexec`.
   - As root it sets a fixed `PATH` and `umask 077`, and treats the staging
     folder as untrusted. It accepts only regular files from the fixed
     list, no symlinks, sizes within the manifest limits, and checks
     `snapshot.json` with `jq` against the schema.
   - It copies into a root-owned staging folder, then replaces each file in
     `/usr/share/sddm/themes/foamy-lock` in one step and writes the drop-in
     last. On any failure, the previous theme and drop-in stay as they were.
   - `--restore` removes only the drop-in and the theme folder, after
     checking that they are Foamy's (the stored manifest matches).
   - Root never decodes images. The helper already re-encoded them in its
     sandbox.
   - The published folder is `0755` with `0644` files: the `sddm` user
     must read it, and `status` (as the user) reads the manifest and file
     sizes. With `umask 077` alone, `status` reports `IO`.
   - The drop-in `/etc/sddm.conf.d/99-zz-foamy-lock.conf` holds
     `[Theme]`, `Current=foamy-lock` and `ThemeDir=/usr/share/sddm/themes`
     (Decision 4).
4. **Studio:** the section, the two dialogs, the states and results.
5. **Docs:** a README section covering what is copied, the root step, the
   Unlock menu interplay, autologin, and how to restore.

## Step 3 contract

Two parts are built in parallel. These are the interfaces between them.

**Theme folder layout.** The installed theme mirrors the plugin's layout, so
the element files keep their relative imports (`../kit`, `shaders/…`):

- `Main.qml`, `metadata.desktop` and `kit/*` come from the plugin's `sddm/`
  folder (`sddm/Main.qml` → `Main.qml`, `sddm/kit/X` → `kit/X`);
- everything else keeps its plugin path (`Layout.js`,
  `elements/ClockElement.qml`, `elements/shaders/aurora.frag.qsb`, …);
- plus `snapshot.json`, `background.png`, `avatar.png`, `manifest.json`
  from `stage`, and `theme.conf`, which the publisher writes.

**`sddm/bundle.txt`** (owned by the greeter part) lists the plugin files
the theme needs, one plugin-relative path per line, mapped as above. Blank
lines and lines starting with `#` are skipped. `stage` copies exactly these
files into the staging folder and lists them in `manifest.json`.

**Manifest names** may contain `/`: a relative path of plain components
(`[A-Za-z0-9._-]`, not `.` or `..`, not starting with `.`), at most 4
levels, at most 255 entries. `status` checks each one without following a
symlink in any component.

**Snapshot additions:** `strings`, the plugin's translation catalog for the
snapshot's `language` (`i18n/<language>.json`, else the part before `-`,
else `{}`), copied as an object. The greeter's `FoamyI18n` reads it, falling
back to the English key.

**`theme.conf`:** `[General]` and one line
`snapshot="<snapshot.json's compact text>"`, in which each `\` becomes
`\\` and each `"` becomes `\"` (QSettings' quoted-string escapes). The
greeter reads `config.snapshot` and `JSON.parse`s it. The publisher (step 4)
writes it; the greeter part's test tooling writes it the same way.

**Greeter behaviour** (the greeter part):

- `Main.qml` builds a view with the members the elements read (as
  `LockView` does), runs `Layout.js` on the snapshot's look, and draws only
  date, clock, account, password, calendar and the background.
- Background: `picture` uses `background.png` (already blurred: no second
  blur), else the look's own source.
- Login: `sddm.login(userModel.lastUser, password, session)`, with the
  session picked as Omarchy's theme does (the `uwsm` one, else
  `sessionModel.lastIndex`); `loginFailed` shows the failure in the field.
- Account: the copied name and avatar only when `lastUser` equals the
  snapshot's `user`; otherwise `userModel`'s name for `lastUser` and the
  initial.
- No fingerprint text. Every screen draws the theme; only the primary
  screen's field takes the keys, like the lock.

## Steps 4 and 5 contract

**Publisher CLI** (step 4), run by Studio as the user:

- `sddm/foamy-lock-login-screen publish <staging-folder>`: `<staging-folder>`
  is a folder `stage` returned. It asks for root once through `pkexec`.
- `sddm/foamy-lock-login-screen restore`: removes our drop-in and theme
  folder through `pkexec`.
- stdout: one JSON line, `{"ok": true}` or `{"ok": false, "code": "<CODE>",
  "error": "<English>"}`, with exit 0 or 1. Its own exits are never 126 or
  127, which are `pkexec`'s: 126 the prompt was dismissed, 127 not
  authorized or no polkit agent (no JSON line then).
- As root, the files are read from the staging folder with the invoking
  user's rights (`setpriv` to `PKEXEC_UID`), so a symlink there can't make
  root read a file the user can't; root then checks each copy's size and
  SHA-256 against `manifest.json`.
- It replaces or removes a theme folder only when it is exactly what Foamy
  installed (every file in its manifest, by size and SHA-256, and nothing
  else) and a drop-in only when its whole text is Foamy's; anything else is
  refused (`NOT_OURS`) and left alone. It checks right before the change.
- An existing theme is replaced in one step (`mv --exchange`), so it is
  never absent; Remove moves the drop-in aside first and puts it back if
  the folder can't follow.
- The root side has its own deadline (`pkexec /usr/bin/timeout … 120`):
  the user's `timeout` can't signal a root process. On it, the run puts the
  previous state back and answers `TIMEOUT`.
- `{"ok": true, "leftovers": true}`: the change was made, but hidden
  temporary entries remain; SDDM ignores them and the next run clears them.
- A failure's line comes after the rollback. When the rollback can't put
  everything back, the code is `ROLLBACK_FAILED` (exit 1) and the error
  names the first failure and what wasn't put back. Until the commit, the
  hidden folder that holds the previous theme (publish's after the
  exchange, restore's after the move) has a `.foamy-lock.rescue-*` name,
  so a theme the rollback couldn't put back stays there; no later run
  sweeps it, and a later run puts it back only when the theme folder is
  missing, Foamy's drop-in is there and the folder is exactly a theme
  Foamy installed. Studio never says "Nothing was changed" for it.

**Studio** (step 5) runs `studio login-screen status` to show the section
and its state, `studio login-screen stage` with the applied look (with
`showsPicture` from `Layout.js`, the colours from `Commons`, the language,
the avatar the lock shows now — asked with `omarchy-shell foamy.lock status`
(`avatarRenderPath`; empty: no avatar; no answer: the copy fails), never
the cached file alone, which outlives a removed photo — and a background
prepared by the `background` kind at most 3840 × 2160), then the publisher
with the returned folder, then `status` again, and compares
`installed.hash` with `stage`'s hash; when the applied look or another
input changed while the copy ran, it checks again with the inputs as they
are now. A change to the lock's rendered avatar file, or to the photo it
comes from (the lock's `avatarPath`, learnt from the same `status`; one
watch, moved when the path changes), makes Studio check again.
