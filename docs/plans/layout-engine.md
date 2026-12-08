# Lock layout format and rendering

## Layout model

**Zones.** There are nine:

| | start | center | end |
|---|---|---|---|
| **top** | `top-start` | `top-center` | `top-end` |
| **middle** | `middle-start` | `middle-center` | `middle-end` |
| **bottom** | `bottom-start` | `bottom-center` | `bottom-end` |

Start/end mean left/right in left-to-right languages, and mirror in
right-to-left ones. Zones and every element are positioned with anchors only
(no `x` arithmetic, no `Column` for horizontal placement), so the existing
`LayoutMirroring.childrenInherit` on the lock surface mirrors them.
Elements in a zone stack by `order` (ties broken by a fixed element order).

**Elements.** Each element is `{ "zone", "style", "order", "hidden" }`.
`hidden` is rejected for the password element.

| Element | Styles (1.3.0) | Hideable | Notes |
|---|---|---|---|
| clock | `thin` (today), `bold` | yes | 12h and 24h rendered in both |
| date | `long` (today), `caps` | yes | `caps` uses `toLocaleUpperCase` |
| account | `avatar` (today), `chip` | yes | `showUserInfo: false` forces hidden |
| password | `pill` (today), `underline` | **no** | fixed size; zones: middle and bottom rows only |
| media | `card` (today), `line` | yes | `showMedia: false` forces hidden |
| status | `text` (today), `icons` | yes | network, battery |

The password element owns everything about authentication: the field, the
unlock hint, the failure, busy and "Unlocking…" states, and the "Fingerprint
reader unavailable" notice (moved in from its current anchor on
`loginColumn`). Every style reserves fixed space for the hint, the failure
line and the notice, so the element's size doesn't change while you type or
when a state changes.

**Background.** `{ "source": "omarchy" | "picture" | "theme" | "black", "path", "blur": 0–1, "dim": 0–0.9 }`.
The default `dim` 0.25 reproduces today's scrim. `omarchy` follows Omarchy's
wallpaper, including video posters, as today. See Background preparation.

**Glass.** `{ "opacity": 0–1 }` scales the alpha of the existing `glass`
colour; a theme's `[lock] background` still sets the colour.

**Presets** (1.3.0), each a full layout object in `Layout.js`:
- `foamy`: the default, today's layout.
- `corner`: the clock bottom-start, the field bottom-end.
- `editorial`: date and clock middle-start, the field below them.
- `zen`: only the field, centred, with heavy blur.
- `field-only`: the last-resort fallback. Not selectable, never fails
  geometry: the field centred on a themed background.

## Config

New optional keys on the existing `foamy.lock` entry in `shell.json`:

```json
{ "id": "foamy.lock",
  "preset": "foamy",
  "layout": { "media": { "zone": "bottom-end" }, "status": { "hidden": true } },
  "background": { "source": "picture", "path": "/home/me/Pictures/lake.jpg", "blur": 0.4, "dim": 0.2 },
  "glass": { "opacity": 0.12 } }
```

- **Merging.** The effective layout is the preset deep-merged with `layout`.
  Only differences are stored, so updates to a preset still reach users.
- **Two validation groups.** Model.parseConfig validates the existing keys
  exactly as today (all-or-nothing, last valid kept). It validates
  `preset`/`layout`/`background`/`glass` separately:
  - If that group is invalid, it uses the last valid layout (the `foamy`
    preset on startup) and adds to `configError`.
  - A layout error never touches the privacy or behaviour keys.
- **Strict names.** Unknown preset, zone, style, element or element key
  names are invalid, so typos show up as `configError` instead of silently
  doing nothing.
- **Privacy precedence.** An element is visible only if both the existing
  switch and the layout allow it. Media hidden by the layout also stops
  artwork preparation (`Artwork.allowed`).
- **Downgrades.** 1.2.0 ignores the new keys.

## Multiple monitors

Each screen already gets its own `LockView` inside a `WlSessionLockSurface`.
Each view keeps its own focused `TextInput`, as today, and all of them share
`Service.enteredPassword`.

**Where the keys go.** Track the active surface with the surface window's
`Window.active`, which is where keystrokes actually arrive. Service keeps
the set of active surfaces.

**What "primary" means.**
- A view is primary if its surface is active, or if no surface is active.
- Primary views show the account and the visible field chrome.
- Non-primary views hide that chrome, but keep their `TextInput` enabled
  and focused at opacity 0. Typing on one makes it active, and so primary,
  within a frame. Its text is already shared.
- A non-primary view also shows its field whenever `enteredPassword` isn't
  empty, so a password being typed is never invisible.

**No Hyprland import.** `Quickshell.Hyprland` isn't used, so there's no
compositor-specific failure path.

**Guarding the screen.** `WlSessionLockSurface.screen` can be null at first;
a view without a known screen is treated as primary until it has one.

**Preview.** The preview overlay is a single layer-shell window and is
always primary.

**Step 0 result (2026-11-07).** Tested with Quickshell 0.3.2 and Hyprland
0.56.2: DP-2 plus a temporary headless output, three lock/unlock cycles. The
instrumentation diff isn't kept in the repo.
- **`Window.active` works.** About 40 ms after `secure=true`, it is true on
  the DP-2 surface and stays false on the other.
- **Hyprland's focus is the wrong source.** Moving Hyprland's focused
  monitor to the headless output and back while locked
  (`hl.dsp.focus({ monitor = … })`) did **not** move keyboard focus: DP-2
  stayed active and the other surface never became active. Hyprland's
  focused monitor and the surface receiving keystrokes can differ, which
  confirms that `Window.active` is the right source.
- **`screen` starts null.** It is null when a surface is created and set
  within about 2 ms, so the null guard is needed.
- **Each surface keeps its own focused input.** Every surface's active
  focus item is its own `passwordInput`, as assumed.
- **Not tested:** moving the pointer to another monitor while locked (the
  Lua cursor dispatcher wasn't found) and real second-monitor hardware. The
  live inputs on every surface keep both safe.

**Non-primary screens show no hint** (decided 2026-11-07).

## Background preparation

Today the Omarchy wallpaper is decoded by Qt inside the lock process, as the
stock lock does; that stays the default path. A user-picked picture and any
blur go through the helper:

- **New helper kind `background`.** The helper decodes the source in the
  existing Bubblewrap + ImageMagick sandbox, which already serves artwork
  and the avatar. It returns a PNG at the largest screen's size, optionally
  blurred and without metadata, cached by source signature, size and blur.
- **Input checks.** The helper checks magic bytes and rejects animated
  images, with byte and pixel limits like the artwork path.
- **When it runs.** It prepares while unlocked, when settings, the
  wallpaper or the screens change, and the lock shows the prepared file.
  Like artwork, it never decodes after the lock starts.
- **Blur everywhere.** Blur therefore works under the software renderer too.
  There's no MultiEffect on the background, and no per-frame cost on a
  3440×1440 screen.
- **`omarchy` source with blur > 0.** The wallpaper goes through the helper.
  If the helper is unavailable, the lock shows the unblurred wallpaper the
  same way it does today.
- **`picture` source.** If the helper is unavailable, or the file is
  missing, rejected or fails to decode, the lock shows the themed background
  and reports `wallpaperError: "picture-unavailable"` (or the helper's code).
  The raw file is never loaded into Qt.
- **Decode errors.** An `Image.status === Image.Error` on the prepared file
  also falls back and sets an error code.
- **Separate wiring.** A separate `Process` and preload entry handle the
  prepared background. The existing wallpaper probe and its poster handling
  stay as they are.

## Code structure

```
LockView.qml           data sources (clock, Networking, UPower, MPRIS state), background,
                       zones, primary, geometry check, fallback stage
elements/Clock.qml  Date.qml  Account.qml  Password.qml  Media.qml  Status.qml
Layout.js              parse/validate/merge, presets lookup, zone rules, primary rule (pure JS)
```

- Elements are presentational: they get the time, network, battery and
  player state as properties from LockView. Only LockView still touches
  `Networking`, `UPower` and the clock, so the render harness keeps patching
  one file.
- `Password.qml` takes today's `TextInput` and its behaviour verbatim:
  - auto-repeat drop, focus forcing, text sync;
  - the submit arrow, hint, failure and busy states, and the fingerprint
    notice.
  It's created directly, never re-parented. Zone placement only changes its
  anchors, and every relayout calls `forcePasswordFocus()`.
- Styles switch with `visible` on sibling items inside each element.
- `objectName`s used by the tests (`inputField`, `passwordInput`, `mediaRow`,
  `statusFooter`, `unlockHint`, `fingerprintNotice`, the RTL checks) are
  kept.

## Safety checks

1. **Model check (Layout.js).**
   - The password element is present, not hidden, uses a valid style, and
     sits in an allowed zone.
   - All names are known and there are no duplicates.
2. **Geometry check (LockView).**
   - **When it runs:** a binding over the password element's rectangle,
     with a 300 ms debounce after changes.
   - **What it checks:** the rectangle stays inside the screen with a
     margin, keeps its fixed size, doesn't intersect another visible
     element's reserved rectangle, and its zone stack fits the zone.
   - **On failure:** the first failure switches that view to `foamy`; a
     failure of `foamy` switches it to `field-only`. Each stage latches until
     the next lock or settings change, so it never flips back and forth.
   - **Reported codes:** `password-offscreen`, `password-overlap`,
     `zone-overflow`.
   - Because sizes are reserved, media appearing, the avatar loading or a
     failure message doesn't move the field.
3. **Legibility floor.** Styles without their own surface (`underline`) keep
   the text shadow, and a minimum `dim` of 0.15 applies behind them. Contrast
   against a photo can't be measured, and the plan doesn't claim to.

## IPC

- `status` gains `preset`, `layout` (effective), `layoutError` and
  `activeSurface`.
- `omarchy-shell foamy.lock previewPreset <name>` opens the existing preview
  overlay with that preset. The name is checked against `Presets`. It
  applies only to the preview's view, never the lock's, and saves nothing.
  `lock preview` is unchanged. Nothing new can unlock anything.

The recorded multi-monitor check did not exercise pointer movement between lock surfaces.
