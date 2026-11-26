import QtQuick
import Quickshell
import Quickshell.Io

// Stands in for Quickshell.Hyprland's Hyprland singleton as the lock's
// display watch reads it: refreshMonitors() asks for the monitor list, and
// each of the two monitors' lastIpcObject changes when the answer comes a
// moment later, as over Hyprland's socket (also when nothing changed): the
// first monitor's, then the second's, in one turn, as Quickshell takes an
// answer. Their dpmsStatus is what $HOME/dpms says: "off" after the fake
// display-off step, "on" after the fake wake or when the test lights the
// display itself, and on before any of them. `answer` "none" gives no
// answer, "garbled" one without a DPMS state.
QtObject {
  id: hyprland
  property string answer: "ok"
  // refreshMonitors() calls.
  property int reads: 0
  readonly property QtObject first: QtObject {
    property var lastIpcObject: ({})
  }
  readonly property QtObject second: QtObject {
    property var lastIpcObject: ({})
  }
  readonly property QtObject monitors: QtObject {
    readonly property var values: [hyprland.first, hyprland.second]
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
  // The second monitor as an answer from before a blank left it: lit.
  function staleSecond() {
    second.lastIpcObject = {
      name: "DP-2",
      disabled: false,
      dpmsStatus: true
    }
  }
  function refreshMonitors() {
    reads++
    if (answer === "none")
      return
    dpms.reload()
    var lit = dpms.text().trim() !== "off"
    var garbled = answer === "garbled"
    var monitor = function (name) {
      var state = {
        name: name,
        disabled: false
      }
      if (!garbled)
        state.dpmsStatus = lit
      return state
    }
    Qt.callLater(function () {
      hyprland.first.lastIpcObject = monitor("DP-1")
      hyprland.second.lastIpcObject = monitor("DP-2")
    })
  }
}
