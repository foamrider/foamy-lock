// Password shell: the real LockView's password field, driven with real key
// and mouse events (QtTest's TestEvent), against a wl-paste stand-in on
// PATH (password.rs). The editor is a read-only TextInput, so Qt never
// reads the clipboard, not even on a clipboard change; the field types and
// deletes, and pastes through kit/clipboard.sh. A paste in flight is the
// field's reader (its FoamyClipboard) being busy: the checks wait for it to
// end instead of for a fixed time. Written into a temporary app by the
// harness.
import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import "Layout.js" as Layout

ShellRoot {
  id: shell
  property int checks: 0
  property int failures: 0
  property var submitted: []
  property int stage: 0
  property double since: 0
  property string cancelledPid: ""
  readonly property string state: Quickshell.env("TEST_CLIPBOARD_STATE")

  function check(ok, label) {
    checks++
    if (ok) {
      console.log("PASS: " + label)
    } else {
      failures++
      console.log("FOAMY FAIL " + label)
    }
  }

  FloatingWindow {
    id: window
    visible: true
    implicitWidth: 1280
    implicitHeight: 720
    color: "#182638"
    LockView {
      id: view
      width: 1280
      height: 720
      userName: "foamy"
      userDisplayName: "Foamy User"
      fingerprintConfigured: false
      loadBackground: false
      reduceMotion: false
      onPasswordTextEdited: function (value) {
        passwordText = value
      }
      onClearFailureRequested: failureMessage = ""
      onSubmitPassword: function (value) {
        shell.submitted = shell.submitted.concat([value])
      }
    }
  }

  TestEvent {
    id: ev
  }

  // Sets what the stand-in wl-paste does next (password.rs).
  Process {
    id: fixture
    property bool done: false
    onExited: fixture.done = true
  }
  function setMode(mode) {
    fixture.done = false
    fixture.command = ["clipboard-fixture", mode]
    fixture.running = true
  }
  // The stand-in's argv of the last paste (QML_XHR_ALLOW_FILE_READ=1).
  function readFile(path) {
    var request = new XMLHttpRequest()
    request.open("GET", "file://" + path, false)
    request.send(null)
    return String(request.responseText || "")
  }

  function findNamed(item, name) {
    if (item.objectName === name)
      return item
    for (var i = 0; i < item.children.length; i++) {
      var found = findNamed(item.children[i], name)
      if (found)
        return found
    }
    return null
  }
  readonly property var input: findNamed(view, "passwordInput")
  readonly property var field: findNamed(view, "inputField")
  readonly property var notice: findNamed(view, "fingerprintNotice")
  // Measure the drawn field against its layout position on every translation.
  property real minOffset: 0
  property real maxOffset: 0
  property bool focusLost: false
  Connections {
    target: shell.field && shell.field.transform.length ? shell.field.transform[0] : null
    function onXChanged() {
      var offset = shell.field.mapToItem(shell.field.parent, 0, 0).x - shell.field.x
      shell.minOffset = Math.min(shell.minOffset, offset)
      shell.maxOffset = Math.max(shell.maxOffset, offset)
      if (!shell.input.activeFocus)
        shell.focusLost = true
    }
  }
  // The field's FoamyClipboard (it has no objectName): busy while a read runs.
  function findReader(item) {
    for (var i = 0; item && i < item.children.length; i++) {
      var child = item.children[i]
      if (typeof child.busy === "boolean" && typeof child.start === "function" && typeof child.cancel === "function")
        return child
    }
    return null
  }
  readonly property var reader: findReader(field)

  function key(code, modifiers) {
    ev.keyClick(code, modifiers || Qt.NoModifier, -1)
  }
  function type(text) {
    for (var i = 0; i < text.length; i++)
      ev.keyClickChar(text.charAt(i), Qt.NoModifier, -1)
  }
  function paste() {
    key(Qt.Key_V, Qt.ControlModifier)
  }
  function elapsed() {
    return Date.now() - shell.since
  }
  function noticeSays(message) {
    return notice.visible && notice.text === message
  }
  function finish() {
    console.log("FOAMY RESULT " + checks + " checks, " + failures + " failed")
    console.log("FOAMY DONE")
    Qt.quit()
  }

  function next() {
    stage++
    since = Date.now()
  }

  Timer {
    interval: 100
    repeat: true
    running: true
    onTriggered: {
      if (shell.since && shell.elapsed() > 15000) {
        shell.check(false, "timed out at stage " + shell.stage)
        shell.finish()
        stop()
        return
      }
      shell.tick()
    }
  }

  function tick() {
    switch (stage) {
    case 0:
      if (!input || !window.visible)
        return
      view.forcePasswordFocus()
      next()
      return
    case 1:
      check(input.activeFocus, "the editor has the keyboard")
      check(reader !== null, "the field has a clipboard reader")
      // The editor is never writable: an editable TextInput reads the
      // clipboard's text on every clipboard change, before any paste.
      check(input.readOnly === true, "the editor is read-only, so Qt never reads the clipboard itself")
      Quickshell.clipboardText = "QT-CHANGED"
      check(input.canPaste === false, "a clipboard change leaves canPaste false: Qt did not read its text")
      // Typing and editing keys, as a user types them.
      type("hunter2")
      check(view.passwordText === "hunter2", "typing reaches the view: " + view.passwordText)
      check(input.cursorVisible && field.view.showPasswordCursor, "the read-only editor still shows its cursor")
      key(Qt.Key_Left)
      key(Qt.Key_Left)
      type("X")
      check(view.passwordText === "hunteXr2", "the cursor moves, and typing inserts at it: " + view.passwordText)
      key(Qt.Key_Backspace)
      check(view.passwordText === "hunter2", "Backspace deletes before the cursor: " + view.passwordText)
      key(Qt.Key_Delete)
      check(view.passwordText === "hunte2", "Delete deletes after it: " + view.passwordText)
      key(Qt.Key_Home, Qt.ShiftModifier)
      type("z")
      check(view.passwordText === "z2", "typing replaces a selection: " + view.passwordText)
      key(Qt.Key_Z, Qt.ControlModifier)
      key(Qt.Key_C, Qt.ControlModifier)
      key(Qt.Key_X, Qt.ControlModifier)
      check(view.passwordText === "z2" && Quickshell.clipboardText === "QT-CHANGED", "Ctrl+Z, Ctrl+C and Ctrl+X neither edit nor type, and copy nothing: " + view.passwordText)
      key(Qt.Key_End)
      key(Qt.Key_Left, Qt.ControlModifier)
      check(input.cursorPosition === 0, "Ctrl+Left moves to the start, as Qt's editable password field does: " + input.cursorPosition)
      key(Qt.Key_Right, Qt.ControlModifier)
      check(input.cursorPosition === 2, "Ctrl+Right moves to the end: " + input.cursorPosition)
      key(Qt.Key_Home)
      key(Qt.Key_Right)
      key(Qt.Key_Backspace, Qt.ShiftModifier)
      check(view.passwordText === "2" && input.cursorPosition === 0, "Shift+Backspace deletes like Backspace: " + view.passwordText)
      type("abc")
      key(Qt.Key_Left)
      key(Qt.Key_Backspace, Qt.ControlModifier)
      check(view.passwordText === "c2" && input.cursorPosition === 0, "Ctrl+Backspace deletes to the start: " + view.passwordText)
      key(Qt.Key_Right)
      key(Qt.Key_Delete, Qt.ControlModifier)
      check(view.passwordText === "c", "Ctrl+Delete deletes to the end: " + view.passwordText)
      key(Qt.Key_A, Qt.ControlModifier)
      key(Qt.Key_Backspace)
      check(view.passwordText === "", "Ctrl+A selects all, and Backspace deletes the selection: " + JSON.stringify(view.passwordText))
      key(Qt.Key_Backspace)
      key(Qt.Key_Delete)
      check(view.passwordText === "", "deleting in an empty field does nothing")
      ev.keyClickChar("ø", Qt.NoModifier, -1)
      ev.keyClickChar("@", Qt.ShiftModifier, -1)
      check(view.passwordText === "ø@", "a non-ASCII letter and a shifted symbol type: " + view.passwordText)
      key(Qt.Key_B, Qt.ControlModifier)
      key(Qt.Key_B, Qt.ControlModifier | Qt.ShiftModifier)
      check(view.passwordText === "ø@", "Ctrl and Ctrl+Shift combinations never type: " + JSON.stringify(view.passwordText))
      key(Qt.Key_Escape)
      check(view.passwordText === "", "Escape clears: " + view.passwordText)
      type("abc")
      key(Qt.Key_U, Qt.ControlModifier)
      check(view.passwordText === "", "Ctrl+U clears: " + view.passwordText)
      setMode("emoji")
      next()
      return
    case 2:
      if (!fixture.done)
        return
      paste()
      next()
      return
    case 3:
      if (view.passwordText === "")
        return
      // A pasted surrogate pair is one character for Backspace and Delete.
      check(view.passwordText === "a\ud83d\ude00b", "the paste holds a surrogate pair: " + JSON.stringify(view.passwordText))
      key(Qt.Key_Left)
      key(Qt.Key_Backspace)
      check(view.passwordText === "ab" && input.cursorPosition === 1, "Backspace deletes the whole pair: " + JSON.stringify(view.passwordText))
      ev.keyClickChar("ø", Qt.NoModifier, -1)
      setMode("emoji")
      next()
      return
    case 4:
      if (!fixture.done)
        return
      paste()
      next()
      return
    case 5:
      if (view.passwordText === "aøb")
        return
      input.cursorPosition = 3
      key(Qt.Key_Delete)
      check(view.passwordText === "aøabb", "Delete deletes the whole pair after the cursor: " + JSON.stringify(view.passwordText))
      key(Qt.Key_Escape)
      setMode("normal")
      next()
      return
    case 6:
      if (!fixture.done)
        return
      // Qt's own clipboard holds other text: Qt's paste must never run.
      Quickshell.clipboardText = "QT-PASTE"
      type("x")
      paste()
      check(view.passwordText === "x", "a paste waits for the bounded read")
      next()
      return
    case 7:
      if (view.passwordText === "x")
        return
      check(view.passwordText === "xs3cret" && input.cursorPosition === 7, "Ctrl+V pastes through the bounded read at the cursor, never through Qt: " + view.passwordText)
      check(readFile(state + ".args").indexOf("--primary") < 0, "Ctrl+V reads the clipboard, not the primary selection")
      key(Qt.Key_Escape)
      key(Qt.Key_Insert, Qt.ShiftModifier)
      next()
      return
    case 8:
      if (view.passwordText === "")
        return
      check(view.passwordText === "s3cret", "Shift+Insert pastes through it too: " + view.passwordText)
      key(Qt.Key_Escape)
      var point = input.mapToItem(window.contentItem, input.width / 2, input.height / 2)
      ev.mouseClick(window.contentItem, point.x, point.y, Qt.MiddleButton, Qt.NoModifier, -1)
      next()
      return
    case 9:
      if (view.passwordText === "")
        return
      check(view.passwordText === "s3cret" && readFile(state + ".args").indexOf("--primary") >= 0, "a middle click pastes the primary selection: " + readFile(state + ".args"))
      key(Qt.Key_Escape)
      setMode("stream")
      next()
      return
    case 10:
      if (!fixture.done)
        return
      paste()
      next()
      return
    case 11:
      if (!notice.visible)
        return
      check(noticeSays("Clipboard text is too large or contains invalid characters.") && view.passwordText === "", "an endless clipboard is refused at the cap, on the notice line: " + notice.text)
      type("q")
      check(!notice.visible && view.passwordText === "q", "the next edit clears the notice")
      key(Qt.Key_Escape)
      // The stand-in answers "late" after 0.4 s from now on.
      setMode("delayed")
      next()
      return
    case 12:
      if (!fixture.done)
        return
      // Type and delete a character before the delayed read answers.
      paste()
      check(reader.busy, "the paste starts a bounded read")
      type("y")
      key(Qt.Key_Backspace)
      next()
      return
    case 13:
      if (reader.busy)
        return
      check(view.passwordText === "" && !notice.visible, "a paste that answers after an edit (even an undone one) is dropped: " + JSON.stringify(view.passwordText))
      // Esc in an empty field changes no text: it must still stop the paste.
      paste()
      check(reader.busy, "the second paste starts a bounded read")
      key(Qt.Key_Escape)
      next()
      return
    case 14:
      if (reader.busy)
        return
      check(view.passwordText === "" && !notice.visible, "Esc stops a paste in flight, even in an empty field: " + JSON.stringify(view.passwordText))
      next()
      return
    case 15:
      // Authentication starts mid-read: the editor is disabled.
      paste()
      check(reader.busy, "the paste before authentication starts a bounded read")
      view.authenticatingPassword = true
      check(!input.enabled, "authentication disables the editor")
      // A fast failed check, in the same tick: the field is live again long
      // before the read answers, so only the cancel can keep the reply out.
      view.authenticatingPassword = false
      view.forcePasswordFocus()
      next()
      return
    case 16:
      if (reader.busy || !input.activeFocus)
        return
      check(view.passwordText === "" && !notice.visible, "a paste started before authentication never lands after it: " + JSON.stringify(view.passwordText))
      // A wl-paste that ignores TERM: the cancel must still end it
      // (kit/clipboard.sh kills the whole read; password.rs checks the pid).
      shell.cancelledPid = readFile(state + ".pid")
      setMode("ignore")
      next()
      return
    case 17:
      if (!fixture.done)
        return
      paste()
      next()
      return
    case 18:
      // Cancel once this paste's wl-paste runs (it wrote its pid).
      var pid = readFile(state + ".pid")
      if (pid === shell.cancelledPid)
        return
      key(Qt.Key_Escape)
      console.log("FOAMY PASTE PID " + pid)
      next()
      return
    case 19:
      if (reader.busy)
        return
      check(view.passwordText === "" && !notice.visible, "a cancelled paste whose wl-paste ignores TERM never lands: " + JSON.stringify(view.passwordText))
      next()
      return
    case 20:
      if (!input.activeFocus)
        return
      type("open")
      key(Qt.Key_Return)
      check(shell.submitted.length === 1 && shell.submitted[0] === "open" && view.passwordText === "", "Enter submits the typed password: " + JSON.stringify(shell.submitted))
      check(minOffset === 0 && maxOffset === 0, "typing and submitting leave the field still")
      if (typeof view.passwordRejected !== "function") {
        check(false, "the session field can receive a password rejection")
        finish()
        return
      }
      view.failureMessage = "Authentication failed"
      view.passwordRejected()
      next()
      return
    case 21:
    case 22:
      if (minOffset === 0 || maxOffset === 0 || field.mapToItem(field.parent, 0, 0).x !== field.x)
        return
      check(minOffset >= -14 && maxOffset <= 14 && !focusLost, "the field swings within 14 px and settles with the editor focused")
      minOffset = 0
      maxOffset = 0
      if (stage === 22)
        view.look = Layout.parseLook({
          layout: {
            password: {
              shake: false
            }
          }
        }).look
      view.passwordRejected()
      next()
      return
    case 23:
      check(minOffset === 0 && maxOffset === 0, "the saved off setting keeps the rejected field still")
      view.reduceMotion = true
      view.look = Layout.defaults()
      view.passwordRejected()
      next()
      return
    case 24:
      check(minOffset === 0 && maxOffset === 0, "reduced motion keeps the rejected field still")
      view.externalPasswordField = true
      view.reduceMotion = false
      view.passwordRejected()
      next()
      return
    case 25:
      if (minOffset === 0 || maxOffset === 0 || view.passwordOffsetX !== 0)
        return
      check(!field.visible, "the sign-in scene can use the offset while its internal editor is hidden")
      finish()
      return
    }
  }
}
