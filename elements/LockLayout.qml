import QtQuick
import QtQuick.Effects
import "../kit"
import "../Model.js" as Model
import "../Layout.js" as Layout

// The lock's look without its services: the look's background and every
// element, placed by zone, column, scale and offset (Layout.js), with the
// geometry check and its fallback, and the members the elements read as
// their `view`. It imports nothing from Quickshell or the Omarchy shell, so
// the login screen (sddm/Main.qml) runs it as it is. Its host gives it the
// theme's colours (the required properties below) and its data:
// LockView.qml adds the lock's services (the clock, network, battery, the
// status's readings) and passes Commons.Color; sddm/Main.qml passes the
// snapshot's.
Item {
  id: root

  // The theme's colours: Commons.Color in the lock, the snapshot's copy of
  // them on the login screen. background, foreground, accent, muted and
  // urgent are Commons.Color's; the lock* ones Commons.Color.lock.*.
  required property color themeBackground
  required property color themeForeground
  required property color accent
  required property color themeMuted
  required property color themeUrgent
  required property color lockBackground
  required property color lockBorder
  required property color lockBorderError
  required property color lockPlaceholder
  required property color lockSelection
  required property color lockText
  required property color lockTextError
  // The lock* colours the theme sets itself ([lock] in shell.toml), by the
  // names above; the others keep the lock's white glass (themeLock).
  property var lockThemed: []
  // Elements this host never shows, whatever the look says (the login
  // screen has no player, status services or weather).
  property var withheld: []

  property string backgroundPath: ""
  property int backgroundVersion: 0
  property bool fingerprintConfigured: false
  property bool fingerprintUnavailable: false
  property bool authenticatingPassword: false
  property string failureMessage: ""
  property int failedAttempts: 0
  // The login greeter can reserve the field geometry and draw its own input.
  property bool externalPasswordField: false
  property bool inputEnabled: true
  // The password field's "Enter password to unlock" (false in the preview
  // overlay, which isn't a lock).
  property bool showUnlockHint: true
  // Its text without a fingerprint (the login screen's says "Enter password").
  property string unlockHintText: FoamyI18n.t("Enter password to unlock")
  property bool loadBackground: true
  property var activePlayer: null
  property string artworkPath: ""
  property bool showUserInfo: true
  property string timeFormat: "24h"
  property string passwordText: ""
  property bool syncingPasswordText: false
  property string userName: ""
  property string userDisplayName: ""
  property string avatarPath: ""
  property int avatarVersion: 0
  // backgroundPath is already blurred to the look's amount (prepared by the
  // helper); otherwise a GPU renderer blurs it here.
  property bool backgroundPrepared: false
  // The look (Layout.js): preset, element zones and styles, background, glass.
  property var look: Layout.defaults()
  // This surface gets the keystrokes (or no surface is known to): it shows
  // the account and the field. Every surface keeps a live password input.
  property bool primary: true
  // Geometry fallback: "" shows `look`; otherwise the preset shown instead,
  // latched until the look changes (each lock creates a new view).
  property string fallbackPreset: ""
  property string layoutError: ""
  // False while the service has blanked the display: nothing moves then.
  property bool displayAwake: true
  // A video background's clip: "" without one (Service sets it only to a
  // clip the helper converted for this file and screen size). It plays
  // (elements/VideoBackdrop.qml, over the poster that backgroundPath shows)
  // only with motion "play" and GPU rendering, and holds its frame while
  // the display is blanked, the view hidden, motion reduced or, with
  // pauseOnBattery, on battery. The first error or a 2 s stall gives up
  // for the rest of this view's lock (a hidden preview tries again).
  property string videoPath: ""
  // GPU rendering; the offscreen tests set it, as they render in software.
  property bool gpuRendering: GraphicsInfo.api !== GraphicsInfo.Software
  // UPower's onBattery in the lock (LockView); a playing background holds still on it.
  property bool onBattery: false
  property bool videoGaveUp: false
  property string videoFailure: ""
  readonly property bool videoWanted: videoPath !== "" && loadBackground && gpuRendering && !videoGaveUp && Layout.playsVideo(effectiveLook.background) && ["omarchy", "picture"].indexOf(effectiveLook.background.source) !== -1
  readonly property bool videoPlaying: videoWanted && visible && displayAwake && !reduceMotion && !(onBattery && Layout.pausesOnBattery(effectiveLook.background))
  readonly property bool videoShown: videoLoader.status === Loader.Ready && videoLoader.item !== null && videoLoader.item.frameSeen
  readonly property var effectiveLook: fallbackPreset ? Layout.preset(fallbackPreset) : look
  readonly property var placed: effectiveLook.elements

  readonly property string displayName: String(userDisplayName || "").trim() || String(userName || "").trim()
  // The lock is an art-directed surface: its own typefaces and white glass
  // over the wallpaper scrim. Missing typefaces fall back to the foamy body
  // and Omarchy fonts; a theme that styles the lock ([lock] in shell.toml)
  // wins over the glass defaults.
  readonly property var installedFonts: Qt.fontFamilies()
  readonly property string textFontFamily: fontOr("Adwaita Sans", FoamyStyle.fontFamily)
  readonly property string displayFontFamily: fontOr("URW Gothic", FoamyStyle.fontFamily)
  readonly property string iconFontFamily: fontOr("JetBrainsMono Nerd Font", FoamyStyle.monoFamily)
  property bool rightToLeft: FoamyI18n.rightToLeft
  readonly property string placeholderText: FoamyI18n.t("Enter password")
  readonly property real uiScale: Math.max(0.82, Math.min(1.12, height / 1080))
  // The centre column at the view's own scale; an element uses contentWidthAt(its scale).
  readonly property real contentWidth: contentWidthAt(uiScale)
  readonly property color foreground: themeLock("lockText", lockText, Qt.rgba(0.98, 0.98, 1, 0.96))
  readonly property color secondary: themeLock("lockPlaceholder", lockPlaceholder, Qt.rgba(0.94, 0.95, 1, 0.68))
  readonly property color glassBase: themeLock("lockBackground", lockBackground, Qt.rgba(0.025, 0.035, 0.065, 0.34))
  // The look's glass: "none" keeps the white glass, "accent" draws the edges
  // in the theme accent over a darker glass, "solid" makes it opaque without
  // edges. The opacity scales the theme's (or default) glass alpha.
  readonly property string glassTint: effectiveLook.glass.tint || "none"
  readonly property color glass: glassAt(effectiveLook.glass.opacity)
  // Free placement: false only reports geometry problems (geometryProblemCode)
  // instead of falling back, for an editor; the lock always latches.
  property bool latchFallback: true
  // The last geometry check's result: "" or a code (see Layout.lookGeometryError).
  property string geometryProblemCode: ""
  readonly property color glassEdge: themeLock("lockBorder", lockBorder, Qt.rgba(0.95, 0.96, 1, 0.18))
  readonly property color glassBorder: glassTint === "accent" ? Qt.rgba(accent.r, accent.g, accent.b, 0.9) : glassTint === "solid" ? Qt.rgba(glassEdge.r, glassEdge.g, glassEdge.b, 0) : glassEdge
  // Drawn lines (the outline clock): the accent with the accent tint.
  readonly property color lineColor: glassTint === "accent" ? accent : foreground
  readonly property color selection: themeLock("lockSelection", lockSelection, Qt.rgba(1, 1, 1, 0.25))
  readonly property bool hasMedia: activePlayer !== null && (String(activePlayer.trackTitle || "") !== "" || String(activePlayer.trackArtist || "") !== "")
  readonly property var userLocale: Qt.locale(FoamyI18n.formatLocale)
  // The clock and date read this: the host's clock (LockView's FoamyWallClock).
  property var now: new Date()
  readonly property bool showPasswordCursor: inputEnabled && !authenticatingPassword && failureMessage.length === 0
  readonly property bool errorState: failureMessage.length > 0
  // Keep the editor focused while invisible so the first character is retained.
  readonly property bool compactLayout: width < 1100 * uiScale
  readonly property bool showPassword: passwordText.length > 0 || authenticatingPassword || errorState
  // Omarchy's animations switch (reduced motion, CPU rendering): LockView
  // passes Commons.Style.reduceMotion.
  property bool reduceMotion: false
  // The session supplies FoamyMotion.duration. The standalone greeter uses
  // the same reduced-motion rule without importing the shell.
  property var motionDuration: ms => reduceMotion ? 0 : ms
  property real passwordOffsetX: 0
  signal passwordRejected
  readonly property bool shakeAllowed: visible && primary && !reduceMotion && Layout.optionValue(placed.password, "shake")
  onPasswordRejected: if (shakeAllowed)
    shakeAnimation.restart()
  onShakeAllowedChanged: if (!shakeAllowed) {
    shakeAnimation.stop()
    passwordOffsetX = 0
  }
  SequentialAnimation on passwordOffsetX {
    id: shakeAnimation
    running: false
    NumberAnimation {
      from: 0
      to: -14
      duration: root.motionDuration(45)
      easing.type: Easing.OutQuad
    }
    NumberAnimation {
      to: 12
      duration: root.motionDuration(65)
      easing.type: Easing.InOutSine
    }
    NumberAnimation {
      to: -8
      duration: root.motionDuration(55)
      easing.type: Easing.InOutSine
    }
    NumberAnimation {
      to: 4
      duration: root.motionDuration(45)
      easing.type: Easing.InOutSine
    }
    NumberAnimation {
      to: 0
      duration: root.motionDuration(40)
      easing.type: Easing.OutQuad
    }
  }
  // A drawn background moves only while it can be seen: the view is shown,
  // the display awake, animations on and the GPU renders.
  readonly property bool motionAllowed: visible && loadBackground && displayAwake && !reduceMotion && GraphicsInfo.api !== GraphicsInfo.Software
  readonly property Item wallpaperItem: wallpaper
  // The background is a picture (the Omarchy wallpaper or a chosen one).
  readonly property bool pictureBackground: ["omarchy", "picture"].indexOf(effectiveLook.background.source) !== -1
  // The current weather, checked (Model.parseWeather's weather) and fresh,
  // or null: the weather element shows only with one. The service fetches
  // it from Foamy Weather; Lock Studio supplies a sample.
  property var weather: null

  signal submitPassword(string password)
  signal passwordTextEdited(string password)
  signal clearFailureRequested
  signal wakeRequested
  signal artworkFailed(string path)
  // The geometry check replaced the look: `error` is the reason, `preset` the
  // one now shown.
  signal layoutFellBack(string error, string preset)
  // The clip failed ("error" or "stall"); the poster stays.
  signal videoFailed(string reason)

  LayoutMirroring.enabled: rightToLeft
  LayoutMirroring.childrenInherit: true

  function fontOr(family, fallback) {
    return installedFonts.indexOf(family) !== -1 ? family : fallback
  }

  // The lock* colours always have a value (theme foreground and friends);
  // only one the theme sets itself (lockThemed) replaces the glass look.
  function themeLock(key, themed, glass) {
    return lockThemed.indexOf(key) !== -1 ? themed : glass
  }

  // Cache-bust profile and wallpaper images when their files change in place.
  function fileUrl(path, version) {
    if (!path)
      return ""
    return Model.fileUrl(path, version)
  }

  // Monitor wake can delay key releases; only deletion should auto-repeat.
  function dropsAutoRepeat(key) {
    return key !== Qt.Key_Backspace && key !== Qt.Key_Delete
  }

  function forcePasswordFocus() {
    if (!externalPasswordField)
      inputField.input.forceActiveFocus()
  }

  function syncPasswordText() {
    if (inputField.input.text === passwordText)
      return
    syncingPasswordText = true
    inputField.input.text = passwordText
    syncingPasswordText = false
  }

  function submitCurrentPassword() {
    if (!inputEnabled || authenticatingPassword || passwordText.length === 0)
      return
    var submitted = passwordText
    passwordTextEdited("")
    submitPassword(submitted)
  }

  function runMediaAction(action) {
    if (!activePlayer)
      return
    Model.runMediaAction(activePlayer, action)
    wakeRequested()
    forcePasswordFocus()
  }

  // Layout: each element sits in its zone, stacked by order. The zone rules
  // reproduce the 1.2.0 positions for the foamy preset (tests/harness parity).
  readonly property real zoneGap: Math.round(14 * uiScale)

  function elementItem(name) {
    switch (name) {
    case "weather":
      return weatherBlock
    case "calendar":
      return calendarBlock
    case "date":
      return dateLabel
    case "clock":
      return clockLabel
    case "account":
      return identityBlock
    case "password":
      return inputField
    case "media":
      return mediaRow
    case "status":
      return statusFooter
    }
    return null
  }

  function elementShown(name) {
    var item = placed[name]
    if (!item || item.hidden)
      return name === "password"
    if (withheld.indexOf(name) !== -1)
      return false
    // "primary": only on the screen that gets the keys (see `primary`).
    if (item.screens === "primary" && !primary)
      return false
    if (name === "account")
      return showUserInfo && primary
    if (name === "media")
      return hasMedia
    if (name === "weather")
      return weather !== null && weather !== undefined
    // Items whose sources have nothing yet leave the status empty.
    if (name === "status")
      return statusFooter.hasContent
    return true
  }

  // Whether the status reads `item`: one of its items, or one of the
  // "system" style's own rows without them.
  function statusShows(item) {
    var status = placed.status
    if (status.items)
      return status.items.indexOf(item) !== -1
    return status.style === "system" && ["uptime", "memory", "load"].indexOf(item) !== -1
  }

  // The ISO week number of a date (the date's "week" style).
  function weekOf(date) {
    return Model.isoWeek(date).week
  }

  // A MET symbol code's icon group (the weather element's icons).
  function weatherGroup(code) {
    return Model.weatherGroup(code)
  }

  function shownMap() {
    var shown = {}
    for (let i = 0; i < Layout.ELEMENTS.length; i++)
      shown[Layout.ELEMENTS[i]] = elementShown(Layout.ELEMENTS[i])
    return shown
  }

  // Logical alignment inside the element (its own `align`, else its zone's
  // column): mirroring flips it with the text.
  function elementAlignment(name) {
    return placed[name].align !== undefined ? placed[name].align : Layout.zoneColumn(placed[name].zone)
  }

  // Where a part `free` px narrower than its box starts in it, on screen,
  // for a logical alignment.
  function alignOffset(align, free) {
    if (align === "center")
      return free / 2
    return (align === "start") !== rightToLeft ? 0 : free
  }

  function gapBefore(name) {
    var item = elementItem(name)
    return item && item.stackGap !== undefined ? item.stackGap : zoneGap
  }

  // The zone's stack as `self` sees it: an element always counts itself, so a
  // hidden one keeps the place it would take (as the 1.2.0 anchors did).
  function zoneStack(zone, self) {
    var shown = shownMap()
    if (self)
      shown[self] = true
    return Layout.stack(placed, zone, shown)
  }

  function stackHeight(zone, self) {
    var names = zoneStack(zone, self)
    var total = 0
    for (let i = 0; i < names.length; i++)
      total += (i > 0 ? gapBefore(names[i]) : 0) + elementItem(names[i]).height
    return total
  }

  function offsetInZone(name) {
    var names = zoneStack(placed[name].zone, name)
    var offset = 0
    for (let i = 0; i < names.length && names[i] !== name; i++)
      offset += elementItem(names[i]).height + gapBefore(names[i + 1])
    return offset
  }

  function edgeMargin(row) {
    return Math.round((row === "top" ? 24 : row === "middle" ? 64 : 32) * uiScale)
  }

  function placeX(name, itemWidth) {
    return zoneX(name, itemWidth) + offsetX(name)
  }

  // Where the zone puts the element, before its offset.
  function zoneX(name, itemWidth) {
    var zone = placed[name].zone
    var row = Layout.zoneRow(zone)
    var column = Layout.screenColumn(zone, rightToLeft)
    // Narrow screens put the middle row's end zone under its start zone.
    if (row === "middle" && Layout.zoneColumn(zone) === "end" && middleStacked())
      column = rightToLeft ? "end" : "start"
    // Narrow screens stack the bottom corners under the field.
    var centred = column === "center" || (row === "bottom" && compactLayout)
    if (placed[name].align !== undefined)
      return alignedX(name, itemWidth, row, column, centred)
    if (centred) {
      return column === "center" ? (width - itemWidth) / 2 : Math.round((width - itemWidth) / 2)
    }
    return column === "start" ? edgeMargin(row) : width - itemWidth - edgeMargin(row)
  }

  // The x of an element with its own `align`: it lines up in its zone's
  // box, the centre column at its scale or, at the sides (and in the narrow
  // screens' centred corners), as wide as the zone's widest element. Without
  // `align` zoneX keeps its placement from before the key, exactly.
  function alignedX(name, itemWidth, row, column, centred) {
    var box = Math.max(itemWidth, column === "center" ? contentWidthAt(elementScale(name)) : zoneWidth(placed[name].zone, name))
    var start = centred ? (width - box) / 2 : column === "start" ? edgeMargin(row) : width - box - edgeMargin(row)
    var x = start + alignOffset(placed[name].align, box - itemWidth)
    return column === "center" ? x : Math.round(x)
  }

  // The widest element in the zone's stack as `self` sees it.
  function zoneWidth(zone, self) {
    var names = zoneStack(zone, self)
    var widest = 0
    for (let i = 0; i < names.length; i++)
      widest = Math.max(widest, elementItem(names[i]).width)
    return widest
  }

  function placeY(name) {
    var zone = placed[name].zone
    var row = Layout.zoneRow(zone)
    var center = Layout.zoneColumn(zone) === "center"
    var total = stackHeight(zone, name)
    var top
    if (row === "top")
      top = center ? Math.max(Math.round(42 * uiScale), Math.round(height * 0.09)) : edgeMargin(row)
    else if (row === "middle" && !center && middleStacked()) {
      let own = Layout.zoneColumn(zone)
      let above = stackHeight("middle-start", own === "start" ? name : undefined)
      let first = Math.round((height - above - 2 * zoneGap - stackHeight("middle-end", own === "end" ? name : undefined)) / 2)
      top = own === "start" ? first : first + above + 2 * zoneGap
    } else if (row === "middle")
      top = Math.round((height - total) / 2)
    else if (center && bottomBand)
      top = height - total - (compactLayout ? bottomReserve() : edgeMargin(row))
    else if (center)
      top = Math.min(height * 0.65, height - total - bottomReserve())
    else if (!compactLayout || Layout.zoneColumn(zone) === "start")
      top = height - edgeMargin(row) - total
    else {
      // Narrow: the end zone sits above the start zone, both centred.
      let below = stackHeight("bottom-start")
      top = height - edgeMargin(row) - (below > 0 ? below + 2 * zoneGap : 0) - total
    }
    return top + offsetInZone(name) + offsetY(name)
  }

  // Narrow screens with both middle side zones in use stack them, the start
  // zone above, both at the start edge (side by side they could collide).
  function middleStacked() {
    return compactLayout && stackHeight("middle-start") > 0 && stackHeight("middle-end") > 0
  }

  // The part of an element that draws: text in the full-width center
  // column is narrower than its item, and lines up in it by its alignment.
  function drawnRect(name) {
    var item = elementItem(name)
    var w = item.width
    if (item.naturalWidth !== undefined && Layout.zoneColumn(placed[name].zone) === "center")
      w = Math.min(item.width, Math.ceil(item.naturalWidth))
    return {
      x: item.x + alignOffset(elementAlignment(name), item.width - w),
      y: item.y,
      width: w,
      height: item.height
    }
  }

  // The drawn rectangle where the zone puts it, without its offset: what the
  // decorations fit and the zone keeps.
  function reservedRect(name) {
    var r = drawnRect(name)
    return {
      x: r.x - offsetX(name),
      y: r.y - offsetY(name),
      width: r.width,
      height: r.height
    }
  }

  // The union of the shown elements' reserved (un-offset) rectangles in
  // `zones`, or null. The view's own shapes no longer use it (Layout.shapeRects
  // measures them from shapeFrame); the layout harness's oracle does: the
  // fixed decorations' Decoration.qml at its DECORATION_BASELINE calls it,
  // so keep it while that comparison stays.
  function zonesRect(zones) {
    var shown = shownMap()
    var left = Infinity, top = Infinity, right = -Infinity, bottom = -Infinity
    for (let i = 0; i < Layout.ELEMENTS.length; i++) {
      let name = Layout.ELEMENTS[i]
      if (!shown[name] || zones.indexOf(placed[name].zone) === -1)
        continue
      let r = reservedRect(name)
      left = Math.min(left, r.x)
      top = Math.min(top, r.y)
      right = Math.max(right, r.x + r.width)
      bottom = Math.max(bottom, r.y + r.height)
    }
    return left === Infinity ? null : {
      x: left,
      y: top,
      width: right - left,
      height: bottom - top
    }
  }

  // The space the bottom-center stack keeps free below it. Narrow screens
  // stack the bottom corners under it (1.2.0 reserved 140 for the media card).
  function bottomReserve() {
    if (!compactLayout)
      return 36 * uiScale
    var start = stackHeight("bottom-start")
    var end = stackHeight("bottom-end")
    var corners = start + end + (start > 0 && end > 0 ? 2 * zoneGap : 0)
    return Math.max(140 * uiScale, corners > 0 ? corners + edgeMargin("bottom") + zoneGap : 0)
  }

  // An element's scale: the view's, for its screen, times the look's.
  function elementScale(name) {
    var scale = placed[name].scale
    return uiScale * (scale === undefined ? 1 : scale)
  }

  function elementOpacity(name) {
    var opacity = placed[name].opacity
    return opacity === undefined ? 1 : opacity
  }

  // The opacity of an element's glass surface: its own, or the look's.
  function elementGlass(name) {
    var glassOpacity = placed[name].glass
    return glassOpacity === undefined ? effectiveLook.glass.opacity : glassOpacity
  }

  // The glass colour at `opacity` (which scales the theme's or the default
  // glass alpha), in the look's tint.
  function glassAt(opacity) {
    if (glassTint === "solid")
      return Qt.rgba(glassBase.r, glassBase.g, glassBase.b, Math.min(1, 0.9 * opacity))
    if (glassTint === "accent")
      return Qt.rgba(glassBase.r * 0.9 + accent.r * 0.1, glassBase.g * 0.9 + accent.g * 0.1, glassBase.b * 0.9 + accent.b * 0.1, Math.max(glassBase.a, 0.55) * opacity)
    return Qt.rgba(glassBase.r, glassBase.g, glassBase.b, glassBase.a * opacity)
  }

  // An element's move from its zone position, in pixels: a fraction of the
  // screen, x mirrored in right-to-left languages like start and end.
  function offsetX(name) {
    var offset = placed[name].offset
    return offset ? Math.round(offset.x * width) * (rightToLeft ? -1 : 1) : 0
  }

  function offsetY(name) {
    var offset = placed[name].offset
    return offset ? Math.round(offset.y * height) : 0
  }

  // The centre column's width for an element at `scale`: it grows with the
  // element, but never past the screen less its margins.
  function contentWidthAt(scale) {
    return Math.min(Math.round(560 * scale), width - Math.round(64 * uiScale))
  }

  // Full content width in the center column, natural width at the sides.
  function textWidth(name, naturalWidth) {
    var limit = contentWidthAt(elementScale(name))
    return Layout.zoneColumn(placed[name].zone) === "center" ? limit : Math.min(limit, naturalWidth)
  }

  // Each shown element's drawn rectangle, by name (for an editor's overlay
  // and the geometry check).
  function shownRects() {
    var rects = {}
    var shown = shownMap()
    for (let i = 0; i < Layout.ELEMENTS.length; i++) {
      let name = Layout.ELEMENTS[i]
      if (shown[name])
        rects[name] = drawnRect(name)
    }
    return rects
  }
  readonly property var elementRects: shownRects()

  // --- shapes (Layout.js "shapes"; drawn by elements/Decoration.qml) -------
  // The bottom-center stack drops into a bottom band: from the look's data
  // alone, never from the shapes' geometry.
  readonly property bool bottomBand: Layout.bottomBand(effectiveLook.background.shapes)
  // Each shown element for the shapes: its zone and style, where it is
  // drawn (elementRects) and where its zone puts it (reserved: without the
  // offset), its surface's corner radius (-1 without one) and its glass.
  function shapeFrame() {
    var elements = {}
    var rects = elementRects
    for (let name in rects) {
      let r = rects[name]
      let item = elementItem(name)
      let dx = offsetX(name), dy = offsetY(name)
      elements[name] = {
        zone: placed[name].zone,
        style: placed[name].style,
        drawn: r,
        reserved: {
          x: r.x - dx,
          y: r.y - dy,
          width: r.width,
          height: r.height
        },
        radius: item.surfaceRadius !== undefined ? item.surfaceRadius : -1,
        glass: elementGlass(name)
      }
    }
    return {
      width: width,
      height: height,
      uiScale: uiScale,
      rightToLeft: rightToLeft,
      compact: compactLayout,
      middleStacked: middleStacked(),
      tint: glassTint,
      glass: effectiveLook.glass.opacity,
      elements: elements
    }
  }
  // The shapes' geometry (Layout.shapeRects): one binding over the element
  // rectangles, so a shape around modules follows an offset, a scale and
  // content that arrives late, in the same frame. Elements never read it.
  readonly property var shapeGeometry: width > 0 && height > 0 ? Layout.shapeRects(effectiveLook.background.shapes, shapeFrame()) : []
  // The modules a shape is the background of (`absorb`): from the data and
  // what is shown, so their own surface goes without reading geometry.
  readonly property var absorbed: {
    var shown = {}
    var map = shownMap()
    for (let i = 0; i < Layout.ELEMENTS.length; i++) {
      let name = Layout.ELEMENTS[i]
      if (map[name])
        shown[name] = {
          zone: placed[name].zone,
          style: placed[name].style
        }
    }
    return Layout.absorbedModules(effectiveLook.background.shapes, shown, {
      compact: compactLayout,
      middleStacked: middleStacked()
    })
  }
  // Whether an element draws its own surface (false under an absorbing shape).
  function surfaceShown(name) {
    return absorbed[name] !== true
  }

  // What is wrong with the geometry shown: "" or a code. The field must be
  // on screen, below the top third and uncovered; every element on screen;
  // and elements in different zones (or moved by an offset) apart. Pure: it
  // changes nothing.
  function geometryProblem() {
    // Nothing to judge before the surface has its size.
    if (!(width > 0 && height > 0))
      return ""
    return Layout.lookGeometryError(placed, shownRects(), width, height, Math.round(4 * uiScale))
  }

  // The elements' own positioners (a Row's or Flow's size and places) run at
  // the next frame's polish, and a timer on a busy machine can come first:
  // the status line then measures its parts at the new scale but its Flow
  // at the old one. Lay them out now, children first.
  function polishElements() {
    function polish(item) {
      for (let i = 0; i < item.children.length; i++)
        polish(item.children[i])
      item.ensurePolished()
    }
    for (let i = 0; i < Layout.ELEMENTS.length; i++) {
      let item = elementItem(Layout.ELEMENTS[i])
      if (item)
        polish(item)
    }
  }

  // Check the geometry and, unless only reporting (latchFallback false),
  // fall back a stage on a problem. It measures laid-out elements, so a
  // fallback is never latched on a half-updated layout.
  function checkGeometry() {
    if (!(width > 0 && height > 0))
      return
    polishElements()
    var error = geometryProblem()
    geometryProblemCode = error
    if (!error || !latchFallback)
      return
    // The user's look falls back to plain foamy (unless it is plain foamy),
    // then to the field-only layout, then nothing more.
    var next
    if (!fallbackPreset) {
      let plainFoamy = JSON.stringify(Layout.canonical(look)) === JSON.stringify(Layout.defaults())
      next = plainFoamy ? Layout.FALLBACK_PRESET : Layout.DEFAULT_PRESET
    } else
      next = Layout.fallbackAfter(fallbackPreset)
    if (!next)
      return
    layoutError = error
    fallbackPreset = next
    layoutFellBack(error, next)
    Qt.callLater(forcePasswordFocus)
  }

  // Everything the check depends on (every shown element's rectangle, so an
  // offset or scale alone counts); any change re-arms the debounce.
  readonly property string geometryKey: [width, height, JSON.stringify(elementRects)].join(",")
  onGeometryKeyChanged: geometryTimer.restart()
  // From a geometry change until its check has run (geometryProblemCode is
  // then current). The debounce restarts on every change, and its timer can
  // fire late on a busy machine, so a fixed wait isn't enough to know.
  readonly property bool geometryPending: geometryTimer.running
  onLookChanged: {
    fallbackPreset = ""
    layoutError = ""
  }

  Timer {
    id: geometryTimer
    interval: 300
    onTriggered: root.checkGeometry()
  }

  // A preview overlay that is hidden may try the clip again next time.
  onLoadBackgroundChanged: if (!loadBackground) {
    videoGaveUp = false
    videoFailure = ""
  }

  onPasswordTextChanged: syncPasswordText()
  onInputEnabledChanged: {
    if (inputEnabled)
      Qt.callLater(forcePasswordFocus)
  }
  Component.onCompleted: {
    syncPasswordText()
    if (inputEnabled)
      Qt.callLater(forcePasswordFocus)
  }

  Rectangle {
    anchors.fill: parent
    color: root.themeBackground

    // The theme's background colour (above) shows while no image is
    // available. A solid colour source paints its colour over it: a theme
    // colour by name (it follows the theme) or a "#rrggbb" Layout checked.
    Rectangle {
      objectName: "solidBackground"
      anchors.fill: parent
      readonly property string spec: Layout.solidColor(root.effectiveLook.background)
      visible: spec !== ""
      color: spec === "background" ? root.themeBackground : spec === "accent" ? root.accent : spec === "muted" ? root.themeMuted : spec === "urgent" ? root.themeUrgent : spec !== "" ? spec : "transparent"
    }

    Image {
      id: wallpaper
      objectName: "lockWallpaper"
      anchors.fill: parent
      readonly property bool wanted: root.pictureBackground
      source: wanted && root.loadBackground && width > 0 && height > 0 ? root.fileUrl(root.backgroundPath, root.backgroundVersion) : ""
      // Under a playing clip, once its first frame is there.
      visible: !root.videoShown
      fillMode: Image.PreserveAspectCrop
      asynchronous: true
      cache: true
      sourceSize.width: width
      sourceSize.height: height
      // Blur needs a GPU renderer (DESIGN.md "Effects"); under the software
      // renderer the wallpaper stays sharp and the dim still applies.
      readonly property real blurAmount: root.backgroundPrepared ? 0 : root.effectiveLook.background.blur
      layer.enabled: blurAmount > 0 && GraphicsInfo.api !== GraphicsInfo.Software
      layer.effect: MultiEffect {
        blurEnabled: true
        blur: wallpaper.blurAmount
        blurMax: 64
        autoPaddingEnabled: false
      }
    }

    // A video background's clip over its poster: loaded (with QtMultimedia)
    // only while it may play; see videoPath.
    Loader {
      id: videoLoader
      objectName: "videoLoader"
      anchors.fill: parent
      active: root.videoWanted
      source: "VideoBackdrop.qml"
    }

    Binding {
      target: videoLoader.item
      property: "path"
      value: root.videoPath
      when: videoLoader.item !== null
    }

    Binding {
      target: videoLoader.item
      property: "playing"
      value: root.videoPlaying
      when: videoLoader.item !== null
    }

    Binding {
      target: videoLoader.item
      property: "blur"
      value: wallpaper.blurAmount
      when: videoLoader.item !== null
    }

    Connections {
      target: videoLoader.item
      ignoreUnknownSignals: true
      function onFailed(reason) {
        root.videoFailure = reason
        root.videoGaveUp = true
        root.videoFailed(reason)
      }
    }

    // The drawn sources (the animations), in the theme's colours.
    Backdrop {
      anchors.fill: parent
      view: root
      readonly property string drawn: Layout.drawnSource(root.effectiveLook.background.source)
      visible: drawn !== ""
      source: visible ? drawn : "aurora"
    }

    // A scrim keeps white type legible; 0.25 (the default) preserves
    // wallpaper detail. The look's `dim` sets it, but an underline or dots
    // field has no surface of its own, so it keeps at least 0.15 behind it.
    Rectangle {
      objectName: "scrim"
      anchors.fill: parent
      // The same holds for a field shown only while typing (password.reveal
      // "typing" on a style whose default is "always"; the pill's own
      // "typing" keeps its 1.2.0 scrim).
      color: Qt.rgba(0.005, 0.01, 0.025, Math.max(root.effectiveLook.background.dim, ["underline", "dots"].indexOf(root.placed.password.style) !== -1 || root.placed.password.reveal === "typing" ? 0.15 : 0))
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      onClicked: {
        root.wakeRequested()
        root.forcePasswordFocus()
      }
      onPositionChanged: root.wakeRequested()
    }

    // The look's shapes behind the elements (background: never checked
    // against the field, never above it, no input).
    Decoration {
      anchors.fill: parent
      view: root
    }

    DateElement {
      id: dateLabel
      view: root
      uiScale: root.elementScale("date")
      opacity: root.elementOpacity("date")
      styleName: root.placed.date.style
      z: 2
      alignment: root.elementAlignment("date")
      visible: root.elementShown("date")
      width: root.textWidth("date", naturalWidth)
      x: root.placeX("date", width)
      y: root.placeY("date")
    }

    ClockElement {
      id: clockLabel
      view: root
      uiScale: root.elementScale("clock")
      opacity: root.elementOpacity("clock")
      glassOpacity: root.elementGlass("clock")
      styleName: root.placed.clock.style
      z: 2
      alignment: root.elementAlignment("clock")
      visible: root.elementShown("clock")
      width: root.textWidth("clock", naturalWidth)
      x: root.placeX("clock", width)
      y: root.placeY("clock")
    }

    AccountElement {
      id: identityBlock
      view: root
      surfaceShown: root.surfaceShown("account")
      uiScale: root.elementScale("account")
      opacity: root.elementOpacity("account")
      glassOpacity: root.elementGlass("account")
      styleName: root.placed.account.style
      alignment: root.elementAlignment("account")
      visible: root.elementShown("account")
      width: chip ? naturalWidth : root.textWidth("account", naturalWidth)
      x: root.placeX("account", width)
      y: root.placeY("account")
    }

    // Always visible: an invisible item can't keep keyboard focus.
    PasswordElement {
      id: inputField
      view: root
      uiScale: root.elementScale("password")
      opacity: root.elementOpacity("password")
      glassOpacity: root.elementGlass("password")
      visible: !root.externalPasswordField
      chromeVisible: root.primary
      styleName: root.placed.password.style
      reveal: Layout.revealOf(root.placed.password)
      widthFactor: Layout.optionValue(root.placed.password, "width")
      heightFactor: Layout.optionValue(root.placed.password, "height")
      textSize: Layout.optionValue(root.placed.password, "textSize")
      submit: Layout.optionValue(root.placed.password, "submit")
      // Leave the placement rectangle in place while the session field shakes.
      transform: Translate {
        x: root.passwordOffsetX
      }
      maskGlyph: Layout.maskGlyph(root.placed.password)
      mutedHint: Layout.optionValue(root.placed.password, "hint") === "muted"
      textAlign: Layout.optionValue(root.placed.password, "textAlign")
      alignment: root.elementAlignment("password")
      x: root.placeX("password", width)
      y: root.placeY("password")
    }

    MediaElement {
      id: mediaRow
      view: root
      surfaceShown: root.surfaceShown("media")
      uiScale: root.elementScale("media")
      opacity: root.elementOpacity("media")
      glassOpacity: root.elementGlass("media")
      styleName: root.placed.media.style
      artwork: root.placed.media.artwork !== false
      visible: root.elementShown("media")
      x: root.placeX("media", width)
      y: root.placeY("media")
    }

    CalendarElement {
      id: calendarBlock
      view: root
      surfaceShown: root.surfaceShown("calendar")
      uiScale: root.elementScale("calendar")
      opacity: root.elementOpacity("calendar")
      glassOpacity: root.elementGlass("calendar")
      styleName: root.placed.calendar.style
      alignment: root.elementAlignment("calendar")
      visible: root.elementShown("calendar")
      x: root.placeX("calendar", width)
      y: root.placeY("calendar")
    }

    StatusElement {
      id: statusFooter
      view: root
      surfaceShown: root.surfaceShown("status")
      uiScale: root.elementScale("status")
      opacity: root.elementOpacity("status")
      glassOpacity: root.elementGlass("status")
      styleName: root.placed.status.style
      items: root.placed.status.items || null
      visible: root.elementShown("status")
      x: root.placeX("status", width)
      y: root.placeY("status")
    }

    WeatherElement {
      id: weatherBlock
      view: root
      surfaceShown: root.surfaceShown("weather")
      uiScale: root.elementScale("weather")
      opacity: root.elementOpacity("weather")
      glassOpacity: root.elementGlass("weather")
      styleName: root.placed.weather.style
      details: root.placed.weather.details || "temperature"
      showLocation: root.placed.weather.location === true
      alignment: root.elementAlignment("weather")
      visible: root.elementShown("weather")
      x: root.placeX("weather", width)
      y: root.placeY("weather")
    }
  }
}
