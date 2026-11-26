import QtQuick
import Quickshell
import Quickshell.Io

// Stands in for Quickshell.Hyprland's Hyprland singleton as the lock's
// display watch reads it: refreshMonitors() asks for the monitor list, and
// the one monitor's lastIpcObject changes when the answer comes a moment
// later, as over Hyprland's socket (also when nothing changed). Its
// dpmsStatus is what $HOME/dpms says: "off" after the fake display-off step,
// "on" after the fake wake or when the test lights the display itself, and
// on before any of them. `answer` "none" gives no answer, "garbled" one
// without a DPMS state.
QtObject {
  id: hyprland
  property string answer: "ok"
  // refreshMonitors() calls.
  property int reads: 0
  readonly property QtObject monitor: QtObject {
    property var lastIpcObject: ({})
  }
  readonly property QtObject monitors: QtObject {
    readonly property var values: [hyprland.monitor]
  }
  readonly property FileView dpms: FileView {
    path: Quickshell.env("HOME") + "/dpms"
    blockAllReads: true
    blockWrites: true
    printErrors: false
  }
  // The display lit from outside the lock, at once ($HOME/dpms "on").
  function light() {
    dpms.setText("on\n")
  }
  function refreshMonitors() {
    reads++
    if (answer === "none")
      return
    dpms.reload()
    var state = {
      name: "fixture",
      disabled: false
    }
    if (answer !== "garbled")
      state.dpmsStatus = dpms.text().trim() !== "off"
    Qt.callLater(function () {
      hyprland.monitor.lastIpcObject = state
    })
  }
}
