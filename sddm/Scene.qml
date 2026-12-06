import QtQuick
import Quickshell
import Quickshell.Io
import "Greeter.js" as Greeter

// This scene draws behind Omarchy's field. Studio exports only local scene data.
LoginScene {
  id: scene
  readonly property var decoded: Greeter.parseSnapshot(file.text())
  readonly property var fieldRect: view.elementRects.password
  readonly property bool usable: decoded.error === "" && !!snapshot.look && parsedLook.valid && !!fieldRect && fieldRect.width > 0 && fieldRect.height > 0
  snapshot: decoded.snapshot
  user: Quickshell.env("OMARCHY_GREETER_USER") || ""
  displayName: user
  primary: true
  enabled: false
  view.externalPasswordField: true
  view.inputEnabled: false

  FileView {
    id: file
    path: "/var/lib/foamy-lock/snapshot.json"
    blockLoading: true
  }
}
