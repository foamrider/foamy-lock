# Lock Studio design

See the [Lock Studio guide](../../README.md#lock-studio) for current installation and editing instructions.

## Decisions

Settled:
1. **Design:** A plus C's free drag, snapping by default, holding Shift turns
   it off, Alt locks the axis (user, 2026-11-08).
2. **One look format, extended.** Free placement is a zone anchor plus an
   offset, not a second layout system. The lock's safety checks and
   fallback cover the new keys.
3. **The new keys ship in foamy-lock 1.3.0**, which isn't released, so
   users see one format change rather than two.
4. **Saving goes through the lock.** The app never writes `shell.json`; it
   calls `omarchy-shell foamy.lock saveLook`, which validates and writes
   through Omarchy (keeping the dotfiles symlink).

5. **Runtime: QML on Quickshell for the window, Rust for everything else**
   (user, 2026-11-08). The window and canvas are a Quickshell config run as
   its own process. All logic with I/O (launching, raising, the launcher
   entry, drafts and undo history on disk, Apply with its reply handling,
   the portal file picker) lives in Rust, as `studio` subcommands of the
   lock's existing multi-call `foamy-lock-helper` (foamy-kit: one helper
   binary per plugin). JavaScript is left only for what must run on every
   pointer move inside the window (snapping maths), like `Layout.js`. Why
   not all Rust: Quickshell's modules are compiled into the `quickshell`
   binary (`/usr/lib/qt6/qml/Quickshell/*` holds only tooling stubs), so
   only Quickshell can run the lock's QML. Omarchy's own apps are
   C++/Qt, but here the canvas must *be* the lock screen. Quickshell loads
   the lock's real `LockView`, elements, kit, i18n and Omarchy `Commons`
   with no stand-ins (see Spike); a C++ app would need fake `qs.Commons`,
   `Quickshell.Io`, `Networking` and `UPower` modules that drift. The existing Rust harness tests it.
6. **Source in the foamy-lock repo, under `studio/`.** App and lock then
   always match (same `Layout.js`, elements and version). At launch the
   app runs from a root the launcher builds outside the plugin folder (see
   Launching). The `foamy-lock-studio` repo is retired; the parts worth
   keeping are ported.
7. **Names:** app id and `.desktop` name `foamy-lock-studio`; launcher
   command `foamy-lock-helper studio`; window title "Lock Studio".

## Look format additions (foamy-lock 1.3.0)

Each element today is `{ zone, style, order, hidden }`. New optional keys,
with defaults that reproduce today's rendering exactly (parity test):

| Key | Type, range | Default | Meaning |
|---|---|---|---|
| `scale` | number 0.5–2.0, multiple of 0.05 (checked as `Math.round(v*20) === v*20` within 1e-9) | 1 | Element size. Password: 0.85–1.5. |
| `opacity` | number 0.3–1.0 | 1 | Element opacity. Password: 0.7–1.0. |
| `offset` | `{ x, y }`, **both required**, each −0.5…0.5 | absent = `{0,0}` | Move from the zone position, as a fraction of screen width (x) and height (y). x mirrors in right-to-left layouts, like start/end. |
| `glass` | number 0–1 | **absent** (the look's `glass.opacity` applies) | Per-element glass surface. Elements with one: media, calendar, analog/ring faces, status pill styles, account chip, password pill/box/card. Password floor 0.08. |
| `screens` | `"all"` \| `"primary"` | `"all"` | Clock, date, media, status, calendar only. "Primary" means the view that has the keys (or every view until one has). Account and password keep the existing rule and reject the key. |

- **Deferred:** `options` (clock seconds, calendar week numbers, media
  progress). Each one is a feature, not an extra key: seconds need a 1 s
  clock gated on `displayAwake`; progress needs MPRIS position polling.
  They come after 1.3.0, each with its own step.
- **Merging** stays shallow per element. `offset` is accepted only whole
  (both `x` and `y`), so a partial offset can't produce NaN. `glass` stays
  absent unless set. `plainFoamy` compares a canonical shape: absent keys
  and their defaults count as equal.
- **Offsets as fractions** keep one look valid across screen sizes (one
  layout on every screen).
- **Offsets don't move the zone stack.** Other elements stay where the
  stack puts them.
- **Decorations follow the reserved, un-offset rectangles.** An offset
  element is drawn where it was moved, but the cinema, strip, sheet, split
  and island surfaces keep fitting the zones. The layout test's "wholly
  inside or outside each surface" rule applies to un-offset elements only.
- **Password rules hold under offsets.** The field's drawn rectangle must
  have its top below one third of the screen height (`password-high`), as
  well as staying on screen and clear of everything else.
- **Downgrade:** 1.2.0 ignores the whole look group, so there is no old
  reader to break.

## Lock changes (foamy-lock)

1. **A `uiScale` seam** (before anything reads `scale`).
   - **Today:** elements read `view.uiScale` directly (108 places, mostly
     Password, Media, Status and Account). The field, dot and content sizes
     are root-level values (`LockView.qml` 65–72).
   - **Change:** give every element its own `uiScale` property, set by
     LockView, and move the field, dot and content sizes into the elements
     as functions of it.
   - **Centre column:** its width (`textWidth`, `contentWidth`) is
     multiplied by the element's scale, clamped to the screen width minus
     margins, so a scaled clock or date actually grows instead of shrinking
     to fit.
   - **Proof:** parity, layout, styles and runtime all unchanged at scale 1.
2. **Layout.js:** keys, ranges, password limits, canonical shape, and the
   new codes in `geometryError`. Node tests for every key, edge and message.
3. **LockView rendering.**
   - **Placement:** `placeX`/`placeY` add the mirrored offset.
   - **Element inputs:** each element gets its own `uiScale`, plus
     `opacity` and `glassOpacity`.
   - **Screens:** `screens: "primary"` hides an element on non-primary
     views.
4. **Geometry check.**
   - **What it compares:** each element's `drawnRect()` (what is painted),
     not `rectOf()`.
   - **What may overlap:** neighbours in the same zone stack, by design
     (clocks pull up into the date with negative gaps). Overlap is checked
     between elements in different zones, and between an offset element and
     everything else.
   - **New codes:** `element-offscreen`, `element-overlap`,
     `password-high`.
   - **Zone overflow:** the earlier plan's claim that it is checked was
     wrong. It isn't, and it stays out of scope.
   - **When it runs:** `geometryKey` is rebuilt from every element's
     rectangle, so a change to an offset or scale alone triggers the check.
5. **A fallback switch, nothing else, for the app.**
   - **The change:** `checkGeometry` splits into a pure `geometryProblem()`
     (returns a code, or "") and the latch, which stays as it is.
   - **One new property:** `latchFallback` (default true). The app sets it
     false to report problems instead of switching presets.
   - **Already in place:** everything else the app needs is a public input
     today. `inputEnabled: false` disables the field, as the preview window
     does. `passwordText`, `failureMessage`, `authenticatingPassword` and
     `activePlayer` drive the preview states. The wake/blank timers and
     authentication live in Service, not LockView.
   - **Rectangles for the overlay:** `elementRects` comes from the existing
     `elementItem()`/`drawnRect()`.
   - **Proof:** the runtime suite (look, settings_and_password, fingerprint)
     stays green.
6. **IPC.**
   - **`saveLook` and `previewLook`:** accept the new keys.
   - **`catalog`:** gains the ranges and moves to `version: 2`, so the app
     notices an older running plugin.
   - **`openStudio`:** none on the lock; the launcher is enough.

Validate the 1.3.0 layout engine on a real lock (still pending) before the
format change is released. Offline work isn't blocked by it.

## Launching

`foamy-lock-helper studio [open]` (Rust):
1. **Builds the app root.** It writes
   `~/.cache/foamy-lock-studio/root/` with links to the plugin's `studio/`
   files, `elements/`, `kit/`, `i18n/`, `LockView.qml`, `Layout.js` and
   `Model.js`. `Commons` links to `$OMARCHY_PATH/shell/Commons` (falling
   back to `/usr/share/omarchy/shell`). It never writes into the plugin
   folder, which the shell watches and reloads on any change. Linking
   single files is spiked first; copying them, as the harness does, is the
   fallback.
2. **Single instance.** If the app is already running, it raises the window
   through the studio's own IPC handler (`raise`), and exits. `-n` alone
   only exits.
3. **Starts it detached:** `quickshell -p <root>`.
4. **`studio install` and `studio uninstall`** write or remove
   `~/.local/share/applications/foamy-lock-studio.desktop` with
   `TryExec=`, `StartupWMClass=foamy-lock-studio` and the icon. Nothing is
   installed unasked; the README says how.

## The app (`studio/`)

```text
studio/shell.qml          //@ pragma AppId foamy-lock-studio; ShellRoot, FloatingWindow, IpcHandler raise
studio/StudioWindow.qml   three panes, keys, quit guard
studio/Canvas.qml         scaled LockView (latchFallback false, inputEnabled false), overlay, drag, resize
studio/Checker.qml        off-stage LockViews per connected screen and reference size → problems
studio/Library.qml        module list (drag source, keyboard moves), scene entries
studio/Inspector.qml      style tiles, scale/opacity/glass, placement, screens
studio/PresetStrip.qml    thumbnails (previews/presets/*.png)
studio/BackgroundPage.qml source, picture, decor, blur, dim, glass, tint
studio/Draft.js           pure: draft, diff against preset, undo/redo, snapping maths
```

- **Strings** go in the root `i18n/{en,no}.json` under `studio.*` keys.
  `FoamyI18n` reads the one folder beside `kit/`.
- **Theme:** follows Omarchy live through `Commons.Color`.
- **DESIGN.md applies:** rows, FoamyPalette, no hex literals, effects gated
  on the graphics API, en+no, right-to-left.

### Canvas

- **What it draws:** `LockView` at the selected monitor's logical size,
  scaled to fit.
  - `displayAwake` follows the window being visible, so drawn backgrounds
    stop while it's hidden or the session is locked.
- **Monitor picker:** the connected screens (`Quickshell.screens`), plus
  1280×720 and 1920×1080 reference sizes.
- **Preview states:** Idle, Typing, Wrong password, No media.
- **Data:** a sample track and sample user, never the user's real media or
  name. Network, battery and the clock are real.
- **Pictures:** decoded only through the lock's sandboxed helper
  (`background` kind, via FoamyNative), as on the lock. Until it's
  prepared, the canvas shows the theme colour.
- **Problems:** `Checker` keeps one hidden `LockView` per connected screen
  and reference size (debounced like the lock, 300 ms). It reports
  `geometryProblem()` per size. The cost (several views) is measured in the
  skeleton step; the fallback is to check only on drop.

### Interaction

- **Select:** click a module on the canvas or in the library. Handles
  appear and the inspector follows.
- **Move: drag with snapping (grid lock).** While dragging, the module
  snaps to the nearest of:
  - **Zone anchors:** where the element would sit in each zone's current
    stack.
  - **Grid:** steps of 1/48 of the screen height in both directions (square
    cells), stored as offset fractions.
  - **Guides:** the screen's centre lines, and other modules' edges and
    centres.

  The snap radius is 8 canvas px, whatever the zoom. The active guide is
  drawn.
- **Drop:**
  - **Zone:** the one whose anchor is nearest; the offset is the rest. The
    zone changes only on drop, so stacks don't jump mid-drag.
  - **Order:** a module entering a zone goes last in its stack.
  - **Password:** only anchors in its allowed zones count, and the drop is
    clamped to its limits.
- **Hold Shift to turn snapping off** while it is held: free placement,
  still clamped to the screen (user, 2026-11-08).
- **Hold Alt to lock the axis:** the drag stays horizontal or vertical,
  whichever it started along. It combines with Shift.
  - Read from key press and release as well as the pointer's modifiers, so
    pressing or releasing mid-drag takes effect without moving the mouse.
- **Resize:** corner handles change `scale` in 0.05 steps; Shift turns that
  snapping off too (the value is rounded to 0.05 on drop).
- **Keyboard** (selected module):
  - Arrows move one grid step; Shift+arrow moves one pixel.
  - Ctrl+arrows move to the neighbouring zone.
  - `+` and `-` scale; Delete hides the module (not the password).
  - `[` and `]` select the previous or next module.
- **App keys:**
  - Tab and Shift+Tab move between controls; F6 moves between panes.
  - Ctrl+Z and Ctrl+Shift+Z undo and redo.
  - Ctrl+Q quits; `?` lists the shortcuts.
- **Accessibility:**
  - The library list does everything the canvas does, so no edit needs a
    pointer.
  - Every control has an accessible name and role, and focus is always
    visible.
- **Library drag:**
  - Dragging a hidden module (e.g. Calendar) onto the canvas shows it at
    the drop point.
  - Dragging a shown one onto the library hides it.
- **Problems** show on the module (outline) and in a bar under the canvas,
  for example "Overlaps the password field on HDMI-A-1".
  - A problem on a connected screen blocks Apply.
  - One only at a reference size is a warning that doesn't block.

### Drafts and saving

- **The draft** is the look being edited, in memory, with undo/redo. It's
  also kept in `~/.local/state/foamy-lock/studio-draft.json` (atomic
  write), so a crash or closing doesn't lose it. On open, if the draft
  differs from the saved look, the app asks: "Continue editing" or "Start
  from saved".
- **Apply** sends `saveLook` with the draft's four look keys.
  - **Replies from the lock:** `ok`, `unchanged`, `invalid-json`,
    `invalid:…`, `locked`, `unsupported` and `no-entry`. Each has its own
    message.
  - **Failures from `omarchy-shell`:** "not responding" (2 s; the call may
    have run), "not ready", "Target not found." and "Function not found."
  - **After any unclear reply,** the app re-reads `catalog` and compares
    `look` and `lookError` instead of retrying blindly. Errors keep the
    draft.
- **In Rust:** `studio draft-load`, `studio draft-save` (look plus a bounded
  undo history, atomic write, 0600), `studio apply` (runs `omarchy-shell`,
  classifies every reply below, re-reads `catalog` when unclear, prints one
  JSON result) and `studio pick-picture` (the portal FileChooser over
  D-Bus). The QML calls them through FoamyNative, one process per action.
- **Preview full screen** sends `previewLook`.
- **Quitting** (Ctrl+Q, or closing the window) with unapplied changes asks
  first.
- **Presets:** picking one replaces the draft's preset, and asks before
  dropping element changes.

Retiring the bar plugin requires a separate decision.
