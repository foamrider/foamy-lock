import QtQuick
import Quickshell
import Quickshell.Services.Greetd
import Quickshell.Io
import "Greeter.js" as Greeter
import "Layout.js" as Layout

// This scene draws behind Omarchy's field. Studio exports only local scene data.
LoginScene {
  id: scene
  readonly property var decoded: Greeter.parseSnapshot(file.text())
  property Item layoutIndicator: null
  readonly property var fieldRect: {
    const editor = view.elementItem("password")?.editorRect
    if (!editor || editor.height <= 0 || editor.height > height)
      return null

    // Splash places its 84:96 lock at 80% of the field height, 15px to the left.
    const left = Math.ceil(15 + editor.height * 0.8 * 84 / 96)
    const w = Math.min(editor.width, width - left)
    if (w <= 0)
      return null
    let x = Math.max(left, Math.min(editor.x, width - w))
    let y = Math.max(0, Math.min(editor.y, height - editor.height))

    // The stock layout switcher's clickable area extends 8px past its label.
    const indicator = layoutIndicator
    let maxX = width - w
    if (indicator && indicator.visible) {
      const hit = Qt.rect(indicator.x - 8, indicator.y - 8, indicator.width + 16, indicator.height + 16)
      const group = (atX, atY) => Qt.rect(atX - left, atY, w + left, editor.height)
      if (Layout.intersects(group(x, y), hit)) {
        const beside = hit.x - w
        const account = view.elementRects.account
        if (beside >= left && !(account && Layout.intersects(group(beside, y), account))) {
          x = beside
        } else {
          // Keep the full input width on narrow screens and clear the account above it.
          y = hit.y - editor.height
          if (account && Layout.intersects(group(x, y), account))
            y = account.y - editor.height
          if (y < 0)
            return null
        }
      }
    }
    // The stock padlock and eye travel with the field. Keep them on screen
    // and clear of the keyboard switcher throughout the feedback.
    if (indicator && indicator.visible && y < indicator.y + indicator.height + 8 && y + editor.height > indicator.y - 8 && x + w <= indicator.x - 8)
      maxX = Math.min(maxX, indicator.x - 8 - w)
    return Qt.rect(Math.max(left, Math.min(x + view.passwordOffsetX, maxX)), y, w, editor.height)
  }
  readonly property bool usable: decoded.error === "" && !!snapshot.look && parsedLook.valid && !!fieldRect && fieldRect.width > 0 && fieldRect.height > 0
  snapshot: decoded.snapshot
  user: Quickshell.env("OMARCHY_GREETER_USER") || ""
  displayName: user
  primary: Window.active
  enabled: false
  view.externalPasswordField: true
  view.inputEnabled: false

  Connections {
    target: Greetd
    enabled: scene.usable && scene.primary
    function onAuthFailure() {
      scene.view.passwordRejected()
    }
  }

  FileView {
    id: file
    path: "/var/lib/foamy-lock/snapshot.json"
    blockLoading: true
  }
}
