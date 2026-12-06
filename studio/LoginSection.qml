pragma ComponentBehavior: Bound
import QtQuick
import "kit"
import "Login.js" as Login

// The login screen page (Library → Scene → Login screen): the state of the
// login screen against the applied look, Copy to login screen and
// Restore Omarchy login screen (each asks first: StudioWindow's dialogs),
// what is running, and how the last copy or restore went. LoginScreen.qml
// owns the state and the processes; this only shows them.
Column {
  id: section

  // The StudioWindow: login (LoginScreen), unapplied, askLogin().
  property var app: null
  readonly property var login: app ? app.login : null
  readonly property string loginState: login ? login.sectionState : "checking"
  readonly property alias copyButton: copyButton
  readonly property alias greetdButton: greetdButton
  readonly property alias sddmButton: sddmButton

  spacing: FoamyStyle.gap

  // The state in words.
  function stateText() {
    var status = login ? login.status : null
    if (loginState === "broken" && status && status.backend === "greetd")
      return FoamyI18n.t(status.supported ? "studio.login.greetd.broken" : "studio.login.greetd.unsupported")
    if (login && login.greetd && ["not-installed", "current", "outdated", "installed"].indexOf(loginState) !== -1)
      return FoamyI18n.t("studio.login.greetd." + loginState)
    switch (loginState) {
    case "legacy":
      return FoamyI18n.t("studio.login.managed")
    case "checking":
      return FoamyI18n.t("studio.login.state.checking")
    case "error":
      return FoamyI18n.t("studio.login.state.error", reasonText(login.statusError))
    case "overridden":
      if (!status.theme)
        return FoamyI18n.t("studio.login.state.overriddenBuiltIn")
      return status.themeSetIn ? FoamyI18n.t("studio.login.state.overriddenIn", [status.theme, status.themeSetIn]) : FoamyI18n.t("studio.login.state.overridden", status.theme)
    case "greetd":
    case "not-installed":
    case "current":
    case "outdated":
    case "installed":
    case "broken":
      return FoamyI18n.t("studio.login.state." + loginState)
    }
    return ""
  }

  // What runs now ("" when nothing does).
  function busyText() {
    if (!login || !login.busy || login.op === "check")
      return ""
    if (login.step === "publish" || login.step === "restore")
      return FoamyI18n.t("studio.login.busy.password")
    return login.step === "status" ? FoamyI18n.t("studio.login.busy.checking") : FoamyI18n.t("studio.login.busy.preparing")
  }

  // A failure's code in words.
  function reasonText(code, action) {
    if (code === "ROLLBACK_FAILED")
      return FoamyI18n.t("studio.login.reason.ROLLBACK_FAILED", action === "restore-sddm" ? "/usr/share/sddm/themes" : "/var/lib")
    if (code === "helper-unavailable")
      return FoamyI18n.t("studio.helperUnavailable")
    var known = ["timeout", "start-failed", "unexpected", "not-possible", "BACKGROUND_MISSING", "NOT_OURS", "BUNDLE_INVALID", "NO_RUNTIME_DIR", "BUSY", "TIMEOUT", "IO", "INVALID_REQUEST", "INVALID_STAGE", "INTERNAL", "lock-status"]
    if (known.indexOf(code) !== -1)
      return FoamyI18n.t("studio.login.reason." + code)
    if (/^(background|avatar|video)-/.test(code) || code === "decoder-unavailable")
      return FoamyI18n.t("studio.login.reason.picture", code)
    return code
  }

  // The last copy or restore in words ("" without one).
  function resultText() {
    var result = login ? login.result : null
    if (!result || result.state !== loginState)
      return ""
    var action = result.action === "copy" ? "copy" : "restore"
    var backend = result.action === "restore-sddm" ? "SDDM" : "greetd"
    switch (result.outcome) {
    case "done":
      return FoamyI18n.t("studio.login.result." + action + ".done", backend)
    case "cancelled":
    case "denied":
      return FoamyI18n.t("studio.login.result." + result.outcome, backend)
    case "unconfirmed":
      if (result.code === "files-left")
        return FoamyI18n.t("studio.login.result.restore.filesLeft", backend)
      return FoamyI18n.t("studio.login.result." + action + ".unconfirmed", [reasonText(result.code, result.action), backend])
    }
    // Refused before the publisher ran, or by the publisher itself after
    // a rollback that worked: nothing changed (Login.unchanged). Otherwise
    // something may have changed: the state above, read again, says what
    // the login screen has now.
    var nothing = Login.unchanged(result.before, result.code)
    return FoamyI18n.t("studio.login.result." + action + (nothing ? ".failedNothing" : ".failed"), [reasonText(result.code, result.action), backend])
  }

  readonly property string result: resultText()
  // Done or cancelled is no problem; anything else is.
  readonly property bool resultGood: !!login && !!login.result && (login.result.outcome === "done" || login.result.outcome === "cancelled")

  PaneNote {
    objectName: "studioLoginState"
    // On the inspector pane's menuFill.
    color: section.loginState === "error" ? FoamyPalette.onSurface(FoamyPalette.error, FoamyPalette.menuFill) : FoamyPalette.secondaryText
    text: section.stateText()
    Accessible.role: section.loginState === "error" ? Accessible.AlertMessage : Accessible.StaticText
  }
  // The applied look is copied, never the draft.
  PaneNote {
    objectName: "studioLoginUnapplied"
    text: section.login && section.login.supportsCopy && section.app && section.app.unapplied && ["checking", "error", "greetd", "hidden"].indexOf(section.loginState) === -1 ? FoamyI18n.t("studio.login.unapplied") : ""
  }
  // Copy needs a readable lock configuration.
  PaneNote {
    objectName: "studioLoginConfig"
    text: section.login && section.login.supportsCopy && !section.login.configValid && section.loginState !== "error" ? FoamyI18n.t("studio.login.configUnreadable") : ""
  }
  // An SDDM copy can coexist with the greetd layout.
  PaneNote {
    objectName: "studioLoginManaged"
    text: section.login && section.login.restoreSddm && (section.login.greetd || section.loginState === "greetd" || section.loginState === "not-installed") ? FoamyI18n.t("studio.login.managed") : ""
  }
  // Foamy's theme is in use, but this look couldn't be compared with it.
  PaneNote {
    objectName: "studioLoginCompare"
    // On the inspector pane's menuFill.
    color: FoamyPalette.onSurface(FoamyPalette.warning, FoamyPalette.menuFill)
    text: section.loginState === "installed" && section.login && section.login.compareError && !section.login.busy ? FoamyI18n.t("studio.login.compareFailed", section.reasonText(section.login.compareError)) : ""
  }

  FoamyButton {
    id: copyButton
    objectName: "studioLoginCopy"
    width: parent.width
    focusable: true
    focus: true
    kind: "primary"
    // Only the supported Omarchy greeter accepts a new layout.
    visible: !!section.login && section.login.supportsCopy && ["error", "hidden", "greetd"].indexOf(section.loginState) === -1
    enabled: !!section.login && section.login.canCopy
    busy: !!section.login && section.login.op === "copy"
    text: FoamyI18n.t("studio.login.copy")
    onClicked: section.app.askLogin("copy")
  }
  FoamyButton {
    id: greetdButton
    objectName: "studioLoginRestoreGreetd"
    width: parent.width
    focusable: true
    visible: !!section.login && section.login.restoreGreetd
    enabled: visible && !section.login.busy
    busy: !!section.login && section.login.op === "restore-greetd"
    text: FoamyI18n.t("studio.login.removeGreetd")
    onClicked: section.app.askLogin("restore-greetd")
  }
  FoamyButton {
    id: sddmButton
    objectName: "studioLoginRestoreSddm"
    width: parent.width
    focusable: true
    visible: !!section.login && section.login.restoreSddm
    enabled: visible && !section.login.busy
    busy: !!section.login && section.login.op === "restore-sddm"
    text: FoamyI18n.t("studio.login.removeSddm")
    onClicked: section.app.askLogin("restore-sddm")
  }
  FoamyButton {
    objectName: "studioLoginRetry"
    focusable: true
    visible: section.loginState === "error"
    enabled: !!section.login && !section.login.busy
    busy: !!section.login && section.login.op === "check"
    text: FoamyI18n.t("studio.login.retry")
    onClicked: section.login.refresh()
  }

  PaneNote {
    objectName: "studioLoginBusy"
    text: section.busyText()
  }
  PaneNote {
    objectName: "studioLoginResult"
    // On the inspector pane's menuFill.
    color: section.resultGood ? FoamyPalette.secondaryText : FoamyPalette.onSurface(FoamyPalette.error, FoamyPalette.menuFill)
    text: section.login && section.login.busy && section.login.op !== "check" ? "" : section.result
    Accessible.role: section.resultGood ? Accessible.StaticText : Accessible.AlertMessage
  }
}
