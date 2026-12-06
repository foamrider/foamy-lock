import QtQuick
import "kit"
import "elements"
import "Layout.js" as Layout
import "Greeter.js" as Greeter

// Presentation shared by SDDM and the Omarchy greeter.
Item {
  id: root

  required property var snapshot
  required property string user
  required property string displayName
  required property bool primary
  property alias view: view
  readonly property string backgroundFile: snapshot.background ? decodeURIComponent(Qt.resolvedUrl("background.png").toString().replace(/^file:\/\//, "")) : ""
  readonly property var parsedLook: Layout.parseLook(Greeter.lookEntry(snapshot, backgroundFile))
  readonly property var look: parsedLook.valid ? parsedLook.look : Layout.parseLook(Greeter.fallbackEntry()).look

  Binding {
    target: FoamyPalette
    property: "colors"
    value: root.snapshot.colors
  }
  Binding {
    target: FoamyI18n
    property: "strings"
    value: root.snapshot.strings
  }
  Binding {
    target: FoamyI18n
    property: "language"
    value: root.snapshot.language
  }
  Binding {
    target: FoamyI18n
    property: "formatLocale"
    value: root.snapshot.formatLocale
  }
  Binding {
    target: FoamyI18n
    property: "rightToLeft"
    value: root.snapshot.rightToLeft
  }

  FoamyWallClock {
    id: clock
  }

  LockLayout {
    id: view
    objectName: "greeterView"
    anchors.fill: parent

    themeBackground: FoamyPalette.pick("background")
    themeForeground: FoamyPalette.pick("foreground")
    accent: FoamyPalette.pick("accent")
    themeMuted: FoamyPalette.pick("muted")
    themeUrgent: FoamyPalette.pick("urgent")
    lockBackground: FoamyPalette.pick("lockBackground")
    lockBorder: FoamyPalette.pick("lockBorder")
    lockBorderError: FoamyPalette.pick("lockBorderError")
    lockPlaceholder: FoamyPalette.pick("lockPlaceholder")
    lockSelection: FoamyPalette.pick("lockSelection")
    lockText: FoamyPalette.pick("lockText")
    lockTextError: FoamyPalette.pick("lockTextError")
    lockThemed: root.snapshot.lockThemed
    withheld: Greeter.WITHHELD

    // The status element's readings, which LockView takes from its services:
    // none here. The status is withheld, but its hidden element still
    // binds to them.
    readonly property bool hasBattery: false
    readonly property int batteryPercentage: 0
    readonly property string networkLabel: ""
    readonly property string networkIcon: ""
    readonly property bool hasVolume: false
    readonly property int volumePercent: 0
    readonly property bool volumeMuted: false
    readonly property bool hasBluetooth: false
    readonly property bool bluetoothEnabled: false
    readonly property int bluetoothConnected: 0
    readonly property string keyboardLayout: ""
    readonly property real systemUptime: -1
    readonly property string systemLoad: ""
    readonly property real memoryTotal: 0
    readonly property real memoryAvailable: 0

    function batteryIcon(level) {
      return ""
    }

    look: root.look
    // SDDM's primary screen, and whichever view has the keys now.
    primary: root.primary
    now: clock.date
    timeFormat: root.snapshot.timeFormat
    // No account without a user to log in.
    showUserInfo: root.snapshot.showUserInfo && root.user !== ""
    userName: root.user
    userDisplayName: root.displayName
    avatarPath: Greeter.showsAvatar(root.snapshot, root.user) ? decodeURIComponent(Qt.resolvedUrl("avatar.png").toString().replace(/^file:\/\//, "")) : ""
    backgroundPath: root.backgroundFile
    // The helper already blurred the copied picture to the look's amount.
    backgroundPrepared: true
    // A login, not an unlock.
    unlockHintText: FoamyI18n.t("Enter password")
    // SDDM gives no feedback on a fingerprint: the field asks for the password.
    fingerprintConfigured: false
    fingerprintUnavailable: false

    onLayoutFellBack: function (error, preset) {
      console.warn("Foamy Lock login screen: the look doesn't fit (" + error + "); showing " + preset)
    }
  }
}
