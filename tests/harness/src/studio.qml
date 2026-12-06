// Lock Studio test driver: loaded by studio/shell.qml (FOAMY_LOCK_STUDIO_TEST=1)
// from the harness's own app root as StudioTest.qml, with the real window and
// StudioWindow handed in. Drives the canvas through its test hooks (the
// functions its pointer and key handlers call), checks the resulting look
// JSON, captures the window and finally waits for the
// harness to raise the window over IPC. Written by tests/harness (studio).
import QtQuick
import QtQuick.Controls as Controls
import Quickshell
import Quickshell.Io
import qs.Commons as Commons
import "kit"
import "Layout.js" as Layout
import "Draft.js" as Draft
import "Model.js" as Model
import "Recipe.js" as Recipe

Item {
  id: test

  property var window: null
  property var studio: null
  readonly property string out: Quickshell.env("FOAMY_LOCK_STUDIO_OUT") || ""
  // A picture to "choose" (the harness wrote it; the chooser never runs).
  readonly property string picture: Quickshell.env("FOAMY_LOCK_STUDIO_PICTURE") || ""
  readonly property var canvas: studio ? studio.canvas : null
  readonly property var view: canvas ? canvas.view : null
  // Right to left (an RTL Omarchy language): start and end swap on screen,
  // and offsets' x mirrors.
  readonly property bool rtl: studio ? studio.rightToLeft : false
  // On screen, towards the centre from the start column.
  readonly property int inward: rtl ? -1 : 1
  property string label: "start"
  property int at: 0
  property bool done: false
  property var saved: ({})

  function fail(message) {
    console.error("STUDIO_FAIL [" + label + "] " + message)
    runner.running = false
    Qt.exit(1)
  }
  function ok(message) {
    console.info("studio ok: " + message)
  }
  function expect(condition, message) {
    if (!condition)
      fail(message)
  }
  function json(value) {
    return JSON.stringify(value)
  }
  // The background page's sections that show (the image, colour, animation).
  function backgroundSections() {
    return ["studioImageSection", "studioColorSection", "studioAnimationSection"].filter(function (name) {
      return find(studio.scenePage, name).visible
    }).join(",")
  }
  function expectDraft(expected) {
    // Key order aside (QML hands objects back sorted).
    if (!Draft.same(studio.draft, JSON.parse(expected)))
      fail("draft " + json(studio.draft) + ", expected " + expected)
  }
  // A segmented choice inside the inspector's pane, every segment's label whole.
  function expectFits(control, what) {
    // Layouts place their items on the next polish; measure the new scale's.
    control.parent.ensurePolished()
    var x = control.mapToItem(studio.inspector, 0, 0).x
    expect(x >= -0.5 && x + control.width <= studio.inspector.width + 0.5, what + ": " + [x, control.width, studio.inspector.width])
    var labels = findAll(control, "segmentLabel")
    expect(labels.length === control.options.length, what + ": " + labels.length + " labels")
    for (var i = 0; i < labels.length; i++)
      expect(!labels[i].truncated && labels[i].width >= labels[i].implicitWidth - 0.5, what + ": " + labels[i].text + " cut " + [labels[i].width, labels[i].implicitWidth])
  }
  function near(a, b, slack) {
    return Math.abs(a - b) <= (slack === undefined ? 1 : slack)
  }
  function reset() {
    canvas.cancelGesture()
    // Saving: the lock's look is the default again; nothing asked or ending.
    studio.session = "ready"
    studio.restoreReport = null
    studio.savedDraft = {
      preset: "foamy"
    }
    studio.quitAsked = false
    studio.quitAfterApply = false
    studio.quitting = false
    studio.quitDone = false
    studio.history = Draft.history({
      preset: "foamy"
    })
    studio.notice = null
    studio.previewDraft = null
    studio.previewState = "idle"
    studio.shortcutsOpen = false
    studio.page = "module"
    studio.selected = "clock"
    studio.selectedShape = -1
    studio.resetAsked = false
    studio.pendingPreset = ""
    studio.libraryDrag = ""
    studio.nameAsked = ""
    studio.nameTarget = ""
    studio.deleteAsked = ""
    studio.applyAfterPreset = null
    studio.presetMenu.close()
  }
  // Run one recipe step on the real control (Recipe.js): open its page from
  // the library (a module's row, a scene page, a shape's row), find the
  // control there by its objectName, and do to it what a person would.
  function recipeStep(step) {
    var root = studio.scenePage
    if (step.page === "module") {
      find(studio.library, "studioLibrary-" + step.module).clicked()
      root = studio.inspector
    } else if (step.page === "background")
      find(studio.library, "studioSceneBackground").clicked()
    else if (step.page === "glass")
      find(studio.library, "studioSceneGlass").clicked()
    else {
      find(studio.library, "studioSceneShapes").clicked()
      if (step.shape !== undefined && step.control !== "studioShape-" + step.shape)
        find(root, "studioShape-" + step.shape).clicked()
    }
    var control = find(root, step.control)
    expect(control !== null && control.visible && control.enabled, "the control " + step.control + " on " + step.page + " (" + (control ? [control.visible, control.enabled] : "missing") + ")")
    switch (step.act) {
    case "toggle":
      control.toggled()
      break
    case "click":
      control.clicked()
      break
    case "choose":
      control.choose()
      break
    case "commit":
      control.committed(step.value)
      break
    case "pick":
      // Tiles choose by their place (as a click or the keyboard does).
      if (control.choose !== undefined && control.options !== undefined)
        control.choose(control.options.indexOf(step.value))
      else
        control.picked(step.value)
      break
    default:
      fail("a step without an act: " + json(step))
    }
  }

  // The first item under `item` with this objectName, or null.
  // A status part's reading: the text after its icon in the part's row.
  function partReading(part) {
    var children = part.children || []
    for (var i = 0; i < children.length; i++) {
      var row = children[i]
      if (row.spacing !== undefined && row.children.length > 1)
        return String(row.children[1].text || "")
    }
    return ""
  }
  function find(item, name) {
    if (!item)
      return null
    if (item.objectName === name)
      return item
    var children = item.children || []
    for (var i = 0; i < children.length; i++) {
      var found = find(children[i], name)
      if (found)
        return found
    }
    return null
  }
  // Every item under `item` with this objectName.
  function findAll(item, name, out) {
    out = out || []
    if (!item)
      return out
    if (item.objectName === name)
      out.push(item)
    var children = item.children || []
    for (var i = 0; i < children.length; i++)
      findAll(children[i], name, out)
    return out
  }
  // A point in `item`, or in the lock view (its pixels), in window pixels.
  function scenePoint(item, x, y) {
    return item.mapToItem(null, x, y)
  }
  function viewToScene(x, y) {
    return view.mapToItem(null, x, y)
  }
  function anchorOf(gesture, zone) {
    for (var i = 0; i < gesture.anchors.length; i++)
      if (gesture.anchors[i].zone === zone)
        return gesture.anchors[i]
    return null
  }
  // Every text input under `item` that has the keyboard.
  function focusedInputs(item, found) {
    if (item.cursorPosition !== undefined && item.activeFocus)
      found.push(item)
    for (var i = 0; i < item.children.length; i++)
      focusedInputs(item.children[i], found)
    return found
  }
  function path(name) {
    return test.out + "/" + name
  }
  // Save the window as PNG (for people) and PPM (for the harness's pixel
  // checks), then continue.
  function capture(name, next) {
    if (!studio.grabToImage(function (result) {
      if (!result.saveToFile(path(name + ".png")) || !result.saveToFile(path(name + ".ppm")))
        fail("saving " + name)
      console.info("STUDIO_CAPTURE " + name + " " + path(name + ".png"))
      next()
    }))
      fail("grabToImage " + name)
  }
  // The shown modules' rectangles in window pixels, for the pixel check.
  function windowRects() {
    var origin = view.mapToItem(studio, 0, 0)
    var rects = {}
    for (var name in view.elementRects) {
      var r = view.elementRects[name]
      rects[name] = {
        x: Math.round(origin.x + r.x * canvas.zoom),
        y: Math.round(origin.y + r.y * canvas.zoom),
        width: Math.round(r.width * canvas.zoom),
        height: Math.round(r.height * canvas.zoom)
      }
    }
    return rects
  }

  // --- saving: the fake omarchy-shell, the draft file, waiting ---------------
  // The harness's stand-in for omarchy-shell is first on PATH; its answer is
  // the mode written here, and it records every call (count, call-<n>).
  readonly property string fake: Quickshell.env("FOAMY_LOCK_STUDIO_FAKE") || ""
  readonly property string draftPath: Quickshell.env("XDG_STATE_HOME") + "/foamy-lock/studio-draft.json"
  property int caughtQuits: 0
  // shell.qml calls this instead of Qt.quit() while the driver runs.
  function catchQuit() {
    caughtQuits++
  }
  // Synchronous, and "" for a file that isn't there (a FileView keeps the
  // last text it read). The harness sets QML_XHR_ALLOW_FILE_READ.
  function readFile(file) {
    var request = new XMLHttpRequest()
    request.open("GET", "file://" + file, false)
    try {
      request.send()
    } catch (error) {
      return ""
    }
    return String(request.responseText || "")
  }
  function writeFile(file, text) {
    writer.path = file
    writer.setText(text)
  }
  function fakeCalls() {
    return Number(readFile(fake + "/count").trim()) || 0
  }
  function fakeCall(n) {
    return readFile(fake + "/call-" + n).replace(/\n$/, "").split("\n")
  }
  function setMode(mode) {
    writeFile(fake + "/mode", mode + "\n")
  }
  // User presets: the fake's answer to savePreset, renamePreset and
  // deletePreset, the lock's entry the app reads, and waiting for a save.
  function setPresetMode(mode) {
    writeFile(fake + "/preset-mode", mode + "\n")
  }
  readonly property string shellJson: Quickshell.env("HOME") + "/.config/omarchy/shell.json"
  function writeEntry(extra) {
    var plugin = {
      id: "foamy.lock",
      timeFormat: "12h"
    }
    for (var key in extra)
      plugin[key] = extra[key]
    writeFile(shellJson, JSON.stringify({
      version: 1,
      plugins: [plugin]
    }) + "\n")
  }
  function savingDone() {
    return !studio.sources.applying && !studio.sources.presetBusy && !studio.applyAfterPreset && studio.notice !== null && studio.notice.kind !== "busy"
  }
  function nameField() {
    return find(studio, "studioPresetName")
  }
  function hasDraft() {
    return readFile(draftPath).trim() !== ""
  }
  // Poll `condition` every 50 ms, then next(); fail after `limit` ms.
  function waitFor(condition, what, next, limit) {
    var deadline = Date.now() + (limit || 15000)
    poller.check = function () {
      try {
        if (condition())
          next()
        else if (Date.now() > deadline)
          fail("timed out waiting for " + (typeof what === "function" ? what() : what))
        else
          poller.restart()
      } catch (error) {
        fail(error + (error.stack ? "\n" + error.stack : ""))
      }
    }
    poller.restart()
  }
  // A look the lock doesn't have yet: the saved one, dimmed by `dim`.
  function unappliedEdit(dim) {
    studio.commit(Draft.setBackground(studio.savedDraft, "dim", dim))
  }
  function settled() {
    return !studio.checker.pending && studio.session === "ready" && studio.unapplied
  }
  function noticeIs(key, kind) {
    return studio.notice && studio.notice.kind === kind && studio.notice.text === key
  }
  // Apply's result for each fake answer: the words, the kind, whether it is
  // saved, and how many calls (two when the first didn't answer).
  readonly property var applyCases: [
    {
      mode: "ok",
      text: "",
      kind: "ok",
      saved: true,
      calls: 1,
      // Lists come back from the helper as sequence wrappers: the saved
      // look keeps them only through the app's plain copy.
      look: {
        preset: "foamy",
        layout: {
          status: {
            items: ["keyboard", "network"]
          }
        },
        background: {
          dim: 0.31
        }
      }
    },
    {
      mode: "invalid",
      text: "studio.result.invalid",
      value: "layout has an unknown element: x",
      kind: "error",
      saved: false,
      calls: 1
    },
    {
      mode: "locked",
      text: "studio.result.locked.apply",
      kind: "warning",
      saved: false,
      calls: 1
    },
    {
      mode: "not-ready",
      text: "studio.result.not-ready",
      kind: "warning",
      saved: false,
      calls: 1
    },
    {
      mode: "not-running",
      text: "studio.result.not-running",
      kind: "error",
      saved: false,
      calls: 1
    },
    {
      mode: "not-responding",
      text: "studio.result.not-responding.apply",
      kind: "warning",
      saved: false,
      calls: 2
    },
    {
      mode: "not-responding-once",
      text: "",
      kind: "ok",
      saved: true,
      calls: 2
    }
  ]
  // One Apply against the fake, checked: a step body.
  function applyCase(index, next) {
    var c = applyCases[index]
    reset()
    setMode(c.mode === "not-responding-once" ? c.mode + ":" + Date.now() : c.mode)
    var before = fakeCalls()
    var saved = studio.savedDraft
    if (c.look)
      studio.commit(c.look)
    else
      unappliedEdit(0.31 + index / 100)
    var sent = studio.draft
    waitFor(settled, "the checker", function () {
      expect(studio.canApply, "Apply is enabled with a change: " + json(studio.draft))
      studio.apply()
      // Changes on a built-in preset ask for a name first; these cases apply as is.
      expect(studio.nameAsked === "new" && find(studio, "studioNameDialog").visible, "Apply asks for a name")
      find(studio, "studioNamePlain").clicked()
      expect(studio.nameAsked === "" && studio.notice && studio.notice.kind === "busy" && !studio.canApply, "applying shows and holds Apply")
      waitFor(function () {
        return !studio.sources.applying && studio.notice && studio.notice.kind !== "busy"
      }, "the apply result", function () {
        // A save says nothing (the unsaved warning goes); a problem says what.
        var expected = !c.text ? "" : c.value ? FoamyI18n.t(c.text, c.value) : FoamyI18n.t(c.text)
        expect(noticeIs(expected, c.kind), c.mode + ": notice " + json(studio.notice) + ", expected " + expected)
        expect(studio.notice.text.indexOf("Saved") === -1 && studio.notice.text.indexOf("in time") === -1, "never the helper's words")
        var calls = fakeCalls() - before
        expect(calls === c.calls, c.mode + ": " + calls + " calls to omarchy-shell")
        var args = fakeCall(fakeCalls())
        expect(args[0] === "foamy.lock" && args[1] === "saveLook" && args.length === 3, "the call: " + json(args))
        expect(args[2] === JSON.stringify(Draft.ordered(sent)), "the look in the lock's key order: " + args[2])
        if (c.saved) {
          expect(Draft.same(studio.savedDraft, sent) && !studio.unapplied && !studio.canApply, c.mode + ": the draft is the saved look")
        } else {
          expect(Draft.same(studio.savedDraft, saved) && studio.unapplied && studio.canApply, c.mode + ": nothing changes, Apply stays")
        }
        // The draft file: deleted after a save, kept otherwise.
        waitFor(function () {
          return studio.sources.draftIdle && hasDraft() === !c.saved
        }, c.mode + ": the draft file " + (c.saved ? "deleted" : "kept"), next)
      })
    })
  }

  FileView {
    id: writer
    printErrors: false
    blockWrites: true
    atomicWrites: false
  }
  Timer {
    id: poller
    interval: 50
    property var check: null
    onTriggered: check()
  }
  // Runs a bash line (the fake Mugshot is written and made executable here).
  Process {
    id: shellLine
    property string line: ""
    command: ["bash", "-c", line]
  }

  FileView {
    id: ipcDone
    path: test.path("ipc-done")
    printErrors: false
    blockLoading: true
  }

  // --- the login screen: the real helper on a fake system tree ---------------
  // `status` and `stage` are the bundled helper's (FOAMY_LOCK_SYSTEM_ROOT
  // points `status` at the harness's tree), reached through the fake
  // `login-helper`, which fails `stage` on demand. The publisher is
  // always the fake (`foamy-lock-login-screen`): it answers what
  // `publish-mode` says and, for ok, installs into the tree as the real one
  // would. A `pkexec` stub first on PATH fails any call loudly.
  readonly property string systemRoot: Quickshell.env("FOAMY_LOCK_SYSTEM_ROOT") || ""
  readonly property var login: studio ? studio.login : null
  // One bash line with arguments, then next() (a failure fails the run).
  function sh(script, args, next) {
    loginShell.callback = next
    loginShell.command = ["bash", "-c", "set -e; " + script, "login-test"].concat(args || [])
    loginShell.running = true
  }
  function setPublish(mode) {
    writeFile(fake + "/publish-mode", mode + "\n")
  }
  function setLoginMode(mode) {
    writeFile(fake + "/login-mode", mode + "\n")
  }
  // What the fake omarchy-shell's `foamy.lock status` says about the
  // avatar ("avatar", "none", "fail"), and how often it was asked.
  function setLockStatus(mode) {
    writeFile(fake + "/lock-status", mode + "\n")
  }
  function lockStatusCalls() {
    return Number(readFile(fake + "/status-count").trim()) || 0
  }
  function installedNames() {
    return JSON.parse(readFile(systemRoot + "/var/lib/foamy-lock/manifest.json")).files.map(function (f) {
      return f.name
    })
  }
  // Real key events to the window's focused item, which then go up its
  // parents as typed keys do (QtTest's TestEvent; its QObject parent
  // names the window, as this driver is outside it).
  property var keyEvents: null
  function key(code, modifiers) {
    if (!keyEvents)
      keyEvents = Qt.createQmlObject("import QtTest\nTestEvent {}", studio, "keyEvents")
    expect(keyEvents.keyClick(code, modifiers === undefined ? Qt.NoModifier : modifiers, -1), "key " + code + " delivered")
  }
  // A real left click in the middle of `item`, through the window.
  function click(item) {
    if (!keyEvents)
      keyEvents = Qt.createQmlObject("import QtTest\nTestEvent {}", studio, "keyEvents")
    expect(keyEvents.mouseClick(item, item.width / 2, item.height / 2, Qt.LeftButton, Qt.NoModifier, -1), "click on " + item.objectName + " delivered")
  }
  // The shown item under `item` whose text is `text`, or null.
  function shownText(item, text) {
    if (!item || !item.visible)
      return null
    if (item.text === text)
      return item
    var children = item.children || []
    for (var i = 0; i < children.length; i++) {
      var found = shownText(children[i], text)
      if (found)
        return found
    }
    return null
  }
  function publishCalls() {
    return readFile(fake + "/publish-calls").split("\n").filter(function (l) {
      return l !== ""
    })
  }
  function loginIdle() {
    return !login.busy
  }
  function loginButton(name) {
    return find(studio.scenePage, name)
  }
  function loginText(name) {
    var item = find(studio.scenePage, name)
    return item && item.visible ? item.text : ""
  }
  // Ask, confirm with the publisher answering `mode`, wait for the end.
  function confirmLogin(action, mode, next) {
    setPublish(mode)
    var calls = publishCalls().length
    var command = action === "copy" ? "publish-greetd" : action === "restore-greetd" ? "restore-greetd" : "restore"
    studio.askLogin(action)
    expect(studio.loginAsked === action && find(studio, "studioLoginDialog").visible, action + " asked: " + studio.loginAsked)
    find(studio, "studioLoginConfirm").clicked()
    expect(studio.loginAsked === "" && login.busy, action + " runs")
    waitFor(function () {
      return loginIdle() && login.result !== null
    }, action + " with " + mode, function () {
      // Cancel and permission go through the publisher too: one call each.
      var made = publishCalls()
      if (login.result.before !== true)
        expect(made.length === calls + 1 && made[made.length - 1].split(" ")[0] === command, "publisher calls " + json(made))
      next(made)
    }, 40000)
  }
  // Switch from SDDM to greetd after opening the SDDM dialog. Confirm on
  // either side of the status callback, with only a greetd file left.
  function staleSddmDialog(queue, next) {
    var alias = systemRoot + "/etc/systemd/system/display-manager.service";
    var legacy = systemRoot + "/usr/share/sddm/themes/foamy-lock";
    var dropin = systemRoot + "/etc/systemd/system/greetd.service.d/99-zz-foamy-lock.conf";
    var calls = publishCalls().length
    sh('mv "$1" "$1.saved"; ln -s /usr/lib/systemd/system/sddm.service "$1"; mkdir -p "$2"', [alias, legacy], function () {
      login.refresh()
      waitFor(loginIdle, "SDDM selected", function () {
        var button = loginButton("studioLoginRestoreSddm")
        expect(button.visible && button.enabled, "SDDM theme can be removed")
        button.clicked()
        var dialog = find(studio, "studioLoginDialog")
        var title = dialog.title
        var body = dialog.body
        sh('mv -Tf "$1.saved" "$1"; rmdir "$2"; touch "$3"', [alias, legacy, dropin], function () {
          login.refresh()
          function confirm() {
            expect(dialog.visible && dialog.title === title && dialog.body === body, "the open dialog still describes only SDDM")
            find(studio, "studioLoginConfirm").clicked()
            waitFor(loginIdle, "SDDM confirmation settled", function () {
              expectResult("failed", "not-possible", FoamyI18n.t("studio.login.result.restore.failedNothing", [FoamyI18n.t("studio.login.reason.not-possible"), "SDDM"]))
              expect(login.restoreGreetd && !login.restoreSddm && publishCalls().length === calls, "confirmation never retargets the greetd override")
              expect(studio.scenePage.loginSection.activeFocus, "the page keeps focus when the SDDM button disappears")
              sh('test -f "$1"; rm "$1"', [dropin], function () {
                login.refresh()
                waitFor(loginIdle, "stock greetd", next)
              })
            })
          }
          if (queue)
            confirm()
          else
            waitFor(loginIdle, "status changed before confirmation", confirm)
        })
      })
    })
  }
  function expectResult(outcome, code, key) {
    var r = login.result
    expect(r && r.outcome === outcome && r.code === code, "result " + json(r) + ", expected " + outcome + " " + code)
    var text = loginText("studioLoginResult")
    expect(text === key, "result text " + JSON.stringify(text) + ", expected " + JSON.stringify(key))
  }
  // The app's content at `width` × `height` (0: the window's size again),
  // then next() once it is laid out. Offscreen, the window itself keeps
  // its size; the content is what the captures show.
  function windowSize(width, height, next) {
    if (width === 0) {
      studio.anchors.fill = studio.parent
    } else {
      studio.anchors.fill = undefined
      studio.width = width
      studio.height = height
    }
    var w = width || window.width, h = height || window.height
    waitFor(function () {
      return near(studio.width, w, 2) && near(studio.height, h, 2)
    }, function () {
      return "the content at " + w + " × " + h + ": " + studio.width + " × " + studio.height
    }, function () {
      Qt.callLater(next)
    }, 5000)
  }
  function captureSizes(name, next) {
    windowSize(1100, 680, function () {
      capture(name + "-min", function () {
        windowSize(1920, 1080, function () {
          capture(name + "-wide", function () {
            windowSize(0, 0, function () {
              capture(name, next)
            })
          })
        })
      })
    })
  }
  Process {
    id: loginShell
    property var callback: null
    stderr: StdioCollector {
      id: loginShellErrors
      waitForEnd: true
    }
    onExited: function (exitCode) {
      if (exitCode !== 0)
        test.fail("login-test shell failed (" + exitCode + "): " + loginShellErrors.text)
      else
        Qt.callLater(callback)
    }
  }

  function loginSteps() {
    var theme = function () {
      return systemRoot + "/var/lib/foamy-lock"
    }
    var foamyCopy = FoamyI18n.t("studio.login.copy")
    return [
      {
        name: "login: supported greetd in use, Foamy layout not installed",
        wait: 0,
        run: function (next) {
          reset()
          expect(systemRoot !== "" && login.helper === "" && login.publisher === "", "the harness's tree, the bundled helper at first")
          // The first check ran on the bundled helper against the tree.
          waitFor(function () {
            return loginIdle() && login.status !== null
          }, "the first check", function () {
            expect(login.sectionState === "not-installed" && login.greetd && login.status.supported && login.status.autologin === true, "status " + json(login.status))
            login.helper = fake + "/login-helper"
            login.publisher = fake + "/foamy-lock-login-screen"
            setLoginMode("real")
            var row = find(studio.library, "studioSceneLogin")
            expect(row.visible && row.detail === FoamyI18n.t("studio.login.detail.not-installed"), "the library row: " + row.visible + " " + row.detail)
            row.clicked()
            expect(studio.page === "login" && studio.scenePage.loginSection.visible, "the login page")
            var copy = loginButton("studioLoginCopy")
            expect(copy.visible && copy.enabled && copy.text === foamyCopy && !loginButton("studioLoginRestoreGreetd").visible, "Copy only")
            expect(loginText("studioLoginState") === FoamyI18n.t("studio.login.greetd.not-installed"), "state text " + loginText("studioLoginState"))
            expect(loginText("studioLoginUnapplied") === "", "nothing unapplied")
            captureSizes("studio-login", next)
          })
        }
      },
      {
        name: "login: the copy dialog says what changes and takes the keys",
        wait: 0,
        run: function (next) {
          var copy = loginButton("studioLoginCopy")
          copy.forceActiveFocus(Qt.TabFocusReason)
          copy.clicked()
          var dialog = find(studio, "studioLoginDialog")
          expect(dialog.visible && studio.questionOpen && dialog.title === foamyCopy, "the dialog")
          expect(find(studio, "studioLoginCancel").activeFocus, "Cancel has the keys")
          var body = dialog.body
          var parts = [FoamyI18n.t("studio.login.greetd.copy"), FoamyI18n.t("studio.login.ask.copy.leftOut", ["media", "status", "fingerprint"].map(function (k) {
              return FoamyI18n.t("studio.login.leftOut." + k)
            }).join(", ")), FoamyI18n.t("studio.login.ask.root"), FoamyI18n.t("studio.login.ask.autologin")]
          expect(body === parts.join("\n\n"), "the copy dialog's text:\n" + body)
          expect(studio.appKey(Qt.Key_Z, Qt.ControlModifier, "") === false, "a question takes no shortcuts")
          // A body that fits takes no scrolling keys.
          var fits = find(dialog, "studioQuestionBody")
          key(Qt.Key_End)
          key(Qt.Key_Down)
          expect(!fits.interactive && fits.contentY === 0 && dialog.visible && find(studio, "studioLoginCancel").activeFocus, "a body that fits stays: " + fits.interactive + " " + fits.contentY)
          captureSizes("studio-login-copy-dialog", function () {
            expect(studio.appKey(Qt.Key_Escape, 0, ""), "Esc closes it")
            expect(!dialog.visible && studio.loginAsked === "" && !login.busy && publishCalls().length === 0, "nothing ran")
            expect(copy.activeFocus, "the keys go back to Copy")
            // Unapplied changes aren't copied: said on the page and in the dialog.
            unappliedEdit(0.5)
            expect(loginText("studioLoginUnapplied") === FoamyI18n.t("studio.login.unapplied"), "the unapplied note")
            studio.askLogin("copy")
            expect(dialog.body.indexOf(FoamyI18n.t("studio.login.unapplied")) !== -1, "the dialog says so too")
            // The longest dialog, at the smallest window: the buttons stay on it.
            windowSize(1100, 680, function () {
              var confirm = find(studio, "studioLoginConfirm")
              var bottom = confirm.mapToItem(studio, 0, confirm.height).y
              expect(bottom <= studio.height - 8, "the buttons fit: " + bottom + " of " + studio.height)
              capture("studio-login-copy-dialog-long", function () {
                // Shorter than the dialog (as with large text): the body
                // scrolls, the title and the buttons stay in the window.
                windowSize(800, 265, function () {
                  var bottom = confirm.mapToItem(studio, 0, confirm.height).y
                  var flick = find(dialog, "studioQuestionBody")
                  var heading = find(dialog, "studioQuestionTitle")
                  expect(bottom <= studio.height - 8, "the buttons in a short window: " + bottom + " of " + studio.height)
                  expect(heading && heading.mapToItem(studio, 0, 0).y >= 8, "the title in a short window")
                  expect(flick && flick.interactive && flick.height < flick.contentHeight, "the body scrolls")
                  // The keys scroll it while Cancel keeps them.
                  var cancel = find(studio, "studioLoginCancel")
                  var end = flick.contentHeight - flick.height
                  expect(cancel.activeFocus && flick.contentY === 0, "Cancel has the keys, at the top")
                  key(Qt.Key_Down)
                  var line = flick.contentY
                  expect(line > 0 && line < end && cancel.activeFocus, "Down scrolls a line: " + line + " of " + end)
                  key(Qt.Key_PageDown)
                  expect(flick.contentY > line && cancel.activeFocus, "Page Down scrolls further: " + flick.contentY)
                  key(Qt.Key_End)
                  expect(near(flick.contentY, end, 0.5) && cancel.activeFocus, "End: the end " + flick.contentY + " of " + end)
                  key(Qt.Key_Down)
                  expect(near(flick.contentY, end, 0.5), "never past the end")
                  key(Qt.Key_Up)
                  expect(flick.contentY < end, "Up scrolls back")
                  key(Qt.Key_Home)
                  expect(flick.contentY === 0 && cancel.activeFocus && dialog.visible && studio.loginAsked === "copy", "Home: the top, the dialog still open")
                  capture("studio-login-copy-dialog-short", function () {
                    windowSize(0, 0, function () {
                      studio.answerLogin(false)
                      studio.history = Draft.history(studio.savedDraft)
                      next()
                    })
                  })
                })
              })
            })
          })
        }
      },
      {
        name: "login: cancelled, not permitted, refused: nothing changes",
        wait: 0,
        run: function (next) {
          var section = studio.scenePage.loginSection
          for (var code of ["INVALID_STAGE", "INTERNAL"])
            expect(section.reasonText(code) === FoamyI18n.t("studio.login.reason." + code), "localized failure: " + code)
          expect(section.reasonText("ROLLBACK_FAILED", "restore-sddm") === FoamyI18n.t("studio.login.reason.ROLLBACK_FAILED", "/usr/share/sddm/themes"), "SDDM recovery directory")
          var cases = [["cancel", "cancelled", "", FoamyI18n.t("studio.login.result.cancelled", "greetd")], ["deny", "denied", "", FoamyI18n.t("studio.login.result.denied", "greetd")], ["not-ours", "failed", "NOT_OURS", FoamyI18n.t("studio.login.result.copy.failedNothing", FoamyI18n.t("studio.login.reason.NOT_OURS"))], ["rollback-failed", "failed", "ROLLBACK_FAILED", FoamyI18n.t("studio.login.result.copy.failed", FoamyI18n.t("studio.login.reason.ROLLBACK_FAILED", "/var/lib"))], ["crash", "failed", "exit-3", FoamyI18n.t("studio.login.result.copy.failed", "exit-3")]]
          var round = function (i) {
            if (i === cases.length)
              return next()
            var c = cases[i]
            confirmLogin("copy", c[0], function (made) {
              expectResult(c[1], c[2], c[3])
              var dir = made[made.length - 1].split(" ")[1]
              expect(dir.indexOf(Quickshell.env("XDG_RUNTIME_DIR") + "/foamy-lock/login-screen/stage-") === 0, "the staged folder " + dir)
              expect(login.sectionState === "not-installed" && loginButton("studioLoginCopy").enabled, c[0] + ": still not installed, " + login.sectionState)
              if (i === 0 || c[0] === "rollback-failed")
                capture(i === 0 ? "studio-login-cancelled" : "studio-login-rollback-failed", function () {
                  round(i + 1)
                })
              else
                round(i + 1)
            })
          }
          round(0)
        }
      },
      {
        name: "login: copied, and status agrees",
        wait: 0,
        run: function (next) {
          confirmLogin("copy", "ok", function () {
            expectResult("done", "", FoamyI18n.t("studio.login.result.copy.done"))
            expect(login.sectionState === "current" && login.status.installed.hash === login.compareHash, "current: " + login.sectionState + " " + json(login.status))
            expect(!loginButton("studioLoginCopy").enabled && loginButton("studioLoginRestoreGreetd").visible && loginButton("studioLoginRestoreGreetd").enabled, "Copy disabled, Restore offered")
            expect(loginText("studioLoginState") === FoamyI18n.t("studio.login.greetd.current"), "matches")
            // What reached the tree: the snapshot, the pictures and the bundle.
            var manifest = JSON.parse(readFile(theme() + "/manifest.json"))
            var names = manifest.files.map(function (f) {
              return f.name
            })
            expect(names[0] === "snapshot.json" && names[1] === "background.png" && names[2] === "avatar.png" && names.indexOf("Scene.qml") !== -1, "files " + names.slice(0, 5))
            var snapshot = JSON.parse(readFile(theme() + "/snapshot.json"))
            expect(snapshot.look.background.source === "picture" && snapshot.look.background.path === undefined && snapshot.timeFormat === "12h" && snapshot.language === FoamyI18n.language && snapshot.files.avatar === "avatar.png" && snapshot.look.layout.media.hidden === true, "snapshot " + json(snapshot).slice(0, 400))
            expect(readFile(fake + "/pkexec-calls") === "", "pkexec never ran")
            captureSizes("studio-login-current", next)
          })
        }
      },
      {
        name: "login: remove only SDDM while the installed greetd layout stays current",
        wait: 0,
        run: function (next) {
          var legacy = systemRoot + "/usr/share/sddm/themes/foamy-lock";
          var hash = login.status.installed.hash
          sh('mkdir -p "$1"; : > "$1/Main.qml"', [legacy], function () {
            login.refresh()
            waitFor(loginIdle, "mixed installation checked", function () {
              var sddm = loginButton("studioLoginRestoreSddm")
              var greetd = loginButton("studioLoginRestoreGreetd")
              expect(sddm.visible && sddm.enabled && sddm.text.indexOf("SDDM") !== -1, "SDDM removal offered")
              expect(greetd.visible && greetd.enabled && greetd.text.indexOf("greetd") !== -1, "greetd removal offered")
              sddm.forceActiveFocus(Qt.TabFocusReason)
              sddm.clicked()
              var dialog = find(studio, "studioLoginDialog")
              expect(dialog.visible && dialog.body.indexOf("/usr/share/sddm/themes/foamy-lock") !== -1, "the dialog names the SDDM files")
              key(Qt.Key_Escape)
              expect(sddm.activeFocus, "Cancel returns focus to the SDDM button")
              captureSizes("studio-login-mixed", function () {
                confirmLogin("restore-sddm", "lie", function () {
                  expectResult("unconfirmed", "files-left", FoamyI18n.t("studio.login.result.restore.filesLeft", "SDDM"))
                  confirmLogin("restore-sddm", "ok", function () {
                    expectResult("done", "", FoamyI18n.t("studio.login.result.restore.done", "SDDM"))
                    expect(login.sectionState === "current" && login.status.installed.hash === hash && greetd.enabled && !sddm.visible, "only the SDDM files disappeared")
                    next()
                  })
                })
              })
            })
          })
        }
      },
      {
        // An earlier match says nothing once a comparison fails.
        name: "login: a failed comparison doesn't keep saying it matches",
        wait: 0,
        run: function (next) {
          setLoginMode("stage-fail")
          login.refresh()
          waitFor(function () {
            return loginIdle()
          }, "the check with stage failing", function () {
            expect(login.sectionState === "installed" && login.compareHash === "" && login.compareError === "BUNDLE_INVALID", "not compared: " + login.sectionState + " " + login.compareHash + " " + login.compareError)
            expect(loginButton("studioLoginCopy").enabled, "Copy offered again")
            setLoginMode("ok")
            login.refresh()
            waitFor(function () {
              return loginIdle() && login.sectionState === "current"
            }, "matching again", next, 40000)
          }, 40000)
        }
      },
      {
        // The lock renders a new photo (renamed into place, as its helper
        // does): no refresh is asked for, the watch notices.
        name: "login: a changed profile photo makes it check again",
        wait: 0,
        run: function (next) {
          // A new photo where the lock reads it (~/.face), written in place
          // as a user's tool would; Studio decodes the photo itself.
          var asked = lockStatusCalls()
          var face = Quickshell.env("HOME") + "/.face";
          sh('cp "$1" "$3/avatar.before"; cp "$2" "$1.new"; mv "$1.new" "$1"', [face, fake + "/poster.png", fake], function () {
            waitFor(function () {
              return loginIdle() && login.sectionState === "outdated"
            }, function () {
              return "out of date after a new photo: " + login.sectionState + " " + login.avatarRevision
            }, function () {
              expect(lockStatusCalls() > asked, "the lock was asked again")
              sh('mv "$2/avatar.before" "$1"', [face, fake], function () {
                waitFor(function () {
                  return loginIdle() && login.sectionState === "current"
                }, "matching again with the old photo", next, 40000)
              })
            }, 40000)
          })
        }
      },
      {
        // AccountsService points the lock at another photo file; the old one
        // is untouched. The lock renders the new one (avatar.png changes), so
        // Studio asks the lock again and follows the new photo.
        name: "login: the lock reading another photo makes it check again",
        wait: 0,
        run: function (next) {
          var other = fake + "/other-face.png";
          var face = Quickshell.env("HOME") + "/.face";
          sh('cp "$1" "$2"; printf %s "$2" > "$3/lock-avatar-path"; cp "$1" "$4.new"; mv "$4.new" "$4"', [fake + "/poster.png", other, fake, login.lockAvatar], function () {
            waitFor(function () {
              return loginIdle() && login.sectionState === "outdated" && login.lockAvatarSource === other
            }, function () {
              return "out of date with the other photo: " + login.sectionState + " " + login.lockAvatarSource
            }, function () {
              sh('rm -f "$2/lock-avatar-path"; cp "$1" "$3.new"; mv "$3.new" "$3"', [face, fake, login.lockAvatar], function () {
                waitFor(function () {
                  return loginIdle() && login.sectionState === "current" && login.lockAvatarSource === face
                }, "matching again with ~/.face", next, 40000)
              })
            }, 40000)
          })
        }
      },
      {
        // shell.json can't be read: the lock keeps its last good settings,
        // which Studio doesn't know, so Copy is off and says why.
        name: "login: an unreadable shell.json stops Copy",
        wait: 0,
        run: function (next) {
          var before = readFile(shellJson)
          writeFile(shellJson, "{ not json\n")
          waitFor(function () {
            return studio.sources.settingsError !== "" && !login.copyPossible
          }, "Copy off with a bad shell.json", function () {
            expect(!loginButton("studioLoginCopy").enabled && loginText("studioLoginConfig") === FoamyI18n.t("studio.login.configUnreadable"), "the note: " + loginText("studioLoginConfig"))
            writeFile(shellJson, before)
            waitFor(function () {
              return studio.sources.settingsError === "" && login.copyPossible && loginIdle()
            }, "Copy back with a good shell.json", next, 40000)
          }, 40000)
        }
      },
      {
        // The photo was removed: the lock's old avatar.png is still in the
        // cache, and the lock still reports it until it locks again (the
        // fake's `stale`). No refresh is asked for: the watch on the photo
        // notices. Studio decodes the photo itself, so the old avatar.png is
        // never copied.
        name: "login: the lock shows no avatar, so none is copied",
        wait: 0,
        run: function (next) {
          var face = Quickshell.env("HOME") + "/.face";
          expect(login.sectionState === "current" && login.lockAvatarSource === face, "matches, the photo watched: " + login.sectionState + " " + login.lockAvatarSource)
          var asked = lockStatusCalls()
          setLockStatus("stale")
          sh('test -s "$1"; mv "$2" "$2.away"', [login.lockAvatar, face], function () {
            waitFor(function () {
              return loginIdle() && login.sectionState === "outdated"
            }, function () {
              return "out of date without the photo: " + login.sectionState + " " + login.avatarRevision
            }, function () {
              expect(lockStatusCalls() > asked, "the lock was asked again")
              confirmLogin("copy", "ok", function () {
                expectResult("done", "", FoamyI18n.t("studio.login.result.copy.done"))
                var snapshot = JSON.parse(readFile(theme() + "/snapshot.json"))
                expect(snapshot.files.avatar === null && installedNames().indexOf("avatar.png") === -1, "no avatar: " + json(snapshot.files) + " " + installedNames().slice(0, 4))
                expect(login.sectionState === "current", "matches without it")
                // The photo is back: the watch notices that too, and the
                // lock's next answer counts.
                setLockStatus("avatar")
                sh('mv "$1.away" "$1"', [face], function () {
                  waitFor(function () {
                    return loginIdle() && login.sectionState === "outdated"
                  }, "out of date with the avatar back", function () {
                    confirmLogin("copy", "ok", function () {
                      expectResult("done", "", FoamyI18n.t("studio.login.result.copy.done"))
                      var again = JSON.parse(readFile(theme() + "/snapshot.json"))
                      expect(again.files.avatar === "avatar.png" && installedNames().indexOf("avatar.png") !== -1, "the avatar copied: " + json(again.files))
                      next()
                    })
                  }, 40000)
                })
              })
            }, 40000)
          })
        }
      },
      {
        name: "login: no answer from the lock: no comparison, and the copy stops",
        wait: 0,
        run: function (next) {
          setLockStatus("fail")
          login.refresh()
          waitFor(function () {
            return loginIdle() && login.sectionState === "installed"
          }, "not compared", function () {
            expect(login.compareError === "lock-status" && loginButton("studioLoginCopy").enabled, "the lock's silence: " + login.compareError)
            var calls = publishCalls().length
            confirmLogin("copy", "ok", function (made) {
              expectResult("failed", "lock-status", FoamyI18n.t("studio.login.result.copy.failedNothing", FoamyI18n.t("studio.login.reason.lock-status")))
              expect(login.result.before === true && made.length === calls, "the publisher never ran: " + json(made))
              setLockStatus("avatar")
              login.refresh()
              waitFor(function () {
                return loginIdle() && login.sectionState === "current"
              }, "matching once the lock answers", next, 40000)
            })
          }, 40000)
        }
      },
      {
        // A picture background replaced in place while Studio is open: the
        // watch on it makes the comparison old, and the old one comes back.
        name: "login: a replaced background picture makes it check again",
        wait: 0,
        run: function (next) {
          var picture = fake + "/login-picture.png";
          sh('cp "$1" "$2"', [fake + "/poster.png", picture], function () {
            studio.savedDraft = {
              preset: "foamy",
              background: {
                source: "picture",
                path: picture
              }
            }
            studio.history = Draft.history(studio.savedDraft)
            waitFor(function () {
              return loginIdle() && login.sectionState === "outdated"
            }, "out of date with the picture look", function () {
              confirmLogin("copy", "ok", function () {
                expectResult("done", "", FoamyI18n.t("studio.login.result.copy.done"))
                sh('cp "$1" "$3/picture.before"; cp "$2" "$1.new"; mv "$1.new" "$1"', [picture, login.lockAvatar, fake], function () {
                  waitFor(function () {
                    return loginIdle() && login.sectionState === "outdated"
                  }, function () {
                    return "out of date after a new picture: " + login.sectionState + " " + login.backgroundRevision
                  }, function () {
                    sh('mv "$2/picture.before" "$1"', [picture, fake], function () {
                      waitFor(function () {
                        return loginIdle() && login.sectionState === "current"
                      }, "matching again with the old picture", next, 40000)
                    })
                  }, 40000)
                })
              })
            }, 40000)
          })
        }
      },
      {
        name: "login: another applied look is out of date",
        wait: 0,
        run: function (next) {
          studio.savedDraft = {
            preset: "foamy",
            background: {
              dim: 0.55
            }
          }
          studio.history = Draft.history(studio.savedDraft)
          waitFor(function () {
            return loginIdle() && login.sectionState === "outdated"
          }, function () {
            return "out of date: " + login.sectionState + " " + login.compareError
          }, function () {
            expect(loginButton("studioLoginCopy").enabled && loginButton("studioLoginRestoreGreetd").enabled, "both buttons")
            expect(loginText("studioLoginState") === FoamyI18n.t("studio.login.greetd.outdated"), "an older look")
            capture("studio-login-outdated", next)
          }, 30000)
        }
      },
      {
        name: "login: changed upstream layout disables Copy and leaves removal available",
        wait: 0,
        run: function (next) {
          var splash = systemRoot + "/usr/share/omarchy/default/splash/ui/Splash.qml";
          sh('cp "$1" "$1.stock"; echo "// Updated" >> "$1"', [splash], function () {
            login.refresh()
            waitFor(function () {
              return loginIdle() && login.sectionState === "broken"
            }, "upstream layout changed", function () {
              expect(loginText("studioLoginState") === FoamyI18n.t("studio.login.greetd.unsupported") && !loginButton("studioLoginCopy").visible && login.restoreGreetd, "stock layout and removal available")
              sh('mv "$1.stock" "$1"', [splash], next)
            })
          })
        }
      },
      {
        name: "login: a modified service drop-in is reported",
        wait: 0,
        run: function (next) {
          var dropin = systemRoot + "/etc/systemd/system/greetd.service.d/99-zz-foamy-lock.conf";
          sh('cp "$1" "$1.before"; echo "# custom" >> "$1"', [dropin], function () {
            login.refresh()
            waitFor(function () {
              return loginIdle() && login.sectionState === "broken"
            }, "changed service override", function () {
              expect(loginButton("studioLoginRestoreGreetd").enabled, "the modified override is visible")
              sh('mv "$1.before" "$1"', [dropin], next)
            })
          })
        }
      },
      {
        name: "login: incomplete theme files",
        wait: 0,
        run: function (next) {
          sh('mv "$1/avatar.png" "$1/../avatar.png.away"', [theme()], function () {
            login.refresh()
            waitFor(function () {
              return loginIdle() && login.sectionState === "broken"
            }, "broken", function () {
              expect(loginText("studioLoginState") === FoamyI18n.t("studio.login.greetd.broken") && loginButton("studioLoginRestoreGreetd").enabled, "incomplete, Restore offered")
              capture("studio-login-broken", function () {
                sh('mv "$1/../avatar.png.away" "$1/avatar.png"', [theme()], next)
              })
            })
          })
        }
      },
      {
        name: "login: the restore dialog, then restored",
        wait: 0,
        run: function (next) {
          login.refresh()
          waitFor(function () {
            return loginIdle() && login.sectionState === "outdated"
          }, "back to out of date", function () {
            var restore = loginButton("studioLoginRestoreGreetd")
            restore.forceActiveFocus(Qt.TabFocusReason)
            restore.clicked()
            var dialog = find(studio, "studioLoginDialog")
            expect(dialog.visible && dialog.title === FoamyI18n.t("studio.login.ask.restore.title", "greetd") && dialog.body === FoamyI18n.t("studio.login.greetd.restore") + "\n\n" + FoamyI18n.t("studio.login.ask.root"), "the restore dialog")
            expect(find(studio, "studioLoginCancel").activeFocus && find(studio, "studioLoginConfirm").text === FoamyI18n.t("studio.login.ask.restore.confirm"), "Cancel has the keys")
            captureSizes("studio-login-restore-dialog", function () {
              studio.answerLogin(false)
              expect(restore.activeFocus, "the keys go back to Restore")
              // A cancelled restore, then the real one.
              confirmLogin("restore-greetd", "cancel", function () {
                expectResult("cancelled", "", FoamyI18n.t("studio.login.result.cancelled", "greetd"))
                expect(login.sectionState === "outdated", "still installed")
                confirmLogin("restore-greetd", "ok", function () {
                  expectResult("done", "", FoamyI18n.t("studio.login.result.restore.done", "greetd"))
                  expect(login.sectionState === "not-installed" && !loginButton("studioLoginRestoreGreetd").visible, "restored: " + login.sectionState)
                  expect(readFile(theme() + "/manifest.json") === "", "the theme folder is gone")
                  next()
                })
              })
            })
          })
        }
      },
      {
        name: "login: the supported greeter can remove a legacy SDDM copy",
        wait: 0,
        run: function (next) {
          var legacy = systemRoot + "/usr/share/sddm/themes/foamy-lock";
          sh('mkdir -p "$1"; : > "$1/Main.qml"', [legacy], function () {
            login.refresh()
            waitFor(function () {
              return loginIdle() && login.sectionState === "not-installed" && login.status.legacySddm
            }, "legacy theme detected", function () {
              expect(login.canCopy && login.restoreSddm && !login.restoreGreetd, "copy new layout or remove old SDDM files")
              confirmLogin("restore-sddm", "lie", function () {
                expectResult("unconfirmed", "files-left", FoamyI18n.t("studio.login.result.restore.filesLeft", "SDDM"))
                confirmLogin("restore-sddm", "ok", function () {
                  expectResult("done", "", FoamyI18n.t("studio.login.result.restore.done", "SDDM"))
                  expect(!login.restoreSddm && !login.status.legacySddm, "legacy files gone")
                  sh('test ! -e "$1"', [legacy], next)
                })
              })
            })
          })
        }
      },
      {
        // timeout's own 126 and 127 must never read as pkexec's.
        name: "login: a missing publisher is a failed start, not a cancel",
        wait: 0,
        run: function (next) {
          var fake = login.publisher
          login.publisher = fake + ".missing"
          studio.askLogin("copy")
          find(studio, "studioLoginConfirm").clicked()
          waitFor(function () {
            return loginIdle() && login.result !== null
          }, "copy with a missing publisher", function () {
            login.publisher = fake
            expectResult("failed", "start-failed", FoamyI18n.t("studio.login.result.copy.failed", FoamyI18n.t("studio.login.reason.start-failed")))
            next()
          }, 40000)
        }
      },
      {
        name: "login: a publisher that says ok without doing it is not believed",
        wait: 0,
        run: function (next) {
          confirmLogin("copy", "lie", function () {
            expectResult("unconfirmed", "not-installed", FoamyI18n.t("studio.login.result.copy.unconfirmed", "not-installed"))
            expect(login.sectionState === "not-installed", "still not installed")
            next()
          })
        }
      },
      {
        name: "login: stage and picture failures stop before the publisher",
        wait: 0,
        run: function (next) {
          setLoginMode("stage-fail")
          confirmLogin("copy", "ok", function (made) {
            expectResult("failed", "BUNDLE_INVALID", FoamyI18n.t("studio.login.result.copy.failedNothing", FoamyI18n.t("studio.login.reason.BUNDLE_INVALID")))
            expect(login.result.before === true, "before the publisher")
            setLoginMode("real")
            // No Omarchy wallpaper: the helper's own BACKGROUND_MISSING.
            var calls = made.length
            studio.sources.wallpaperPath = ""
            confirmLogin("copy", "ok", function (after) {
              expectResult("failed", "BACKGROUND_MISSING", FoamyI18n.t("studio.login.result.copy.failedNothing", FoamyI18n.t("studio.login.reason.BACKGROUND_MISSING")))
              expect(after.length === calls, "the publisher never ran: " + json(after))
              capture("studio-login-failed", function () {
                studio.sources.refreshWallpaper()
                waitFor(function () {
                  return studio.sources.wallpaperPath !== ""
                }, "the wallpaper back", next)
              })
            })
          })
        }
      },
      {
        name: "login: a check that fails shows, and Retry",
        wait: 0,
        run: function (next) {
          sh('chmod 000 "$1/etc/greetd/config.toml"', [systemRoot], function () {
            login.refresh()
            waitFor(function () {
              return loginIdle() && login.sectionState === "error"
            }, "the error", function () {
              var row = find(studio.library, "studioSceneLogin")
              expect(row.visible && login.statusError === "IO", "the section stays: " + login.statusError)
              expect(loginText("studioLoginState") === FoamyI18n.t("studio.login.state.error", FoamyI18n.t("studio.login.reason.IO")) && !loginButton("studioLoginCopy").visible, "the error, no Copy")
              var retry = loginButton("studioLoginRetry")
              expect(retry.visible && retry.enabled, "Retry")
              capture("studio-login-error", function () {
                sh('chmod 0644 "$1/etc/greetd/config.toml"', [systemRoot], function () {
                  retry.clicked()
                  waitFor(function () {
                    return loginIdle() && login.sectionState === "not-installed"
                  }, "back after Retry", next)
                })
              })
            })
          })
        }
      },
      {
        name: "login: an active SDDM installation offers no Copy action",
        wait: 0,
        run: function (next) {
          var alias = systemRoot + "/etc/systemd/system/display-manager.service";
          var calls = publishCalls().length
          sh('mv "$1" "$1.saved"; ln -s /usr/lib/systemd/system/sddm.service "$1"; mkdir -p "$2/usr/bin"; touch "$2/usr/bin/sddm-greeter-qt6"; chmod 0755 "$2/usr/bin/sddm-greeter-qt6"', [alias, systemRoot], function () {
            login.refresh()
            waitFor(function () {
              return loginIdle() && !login.greetd
            }, "SDDM selected", function () {
              studio.askLogin("copy")
              expect(!login.canCopy && !loginButton("studioLoginCopy").visible && studio.loginAsked === "" && publishCalls().length === calls, "SDDM cannot dispatch Copy")
              sh('mv -Tf "$1.saved" "$1"', [alias], function () {
                login.refresh()
                waitFor(function () {
                  return loginIdle() && login.greetd
                }, "stock greeter again", next)
              })
            })
          })
        }
      },
      {
        name: "login: switching managers while the SDDM removal dialog is open",
        wait: 0,
        run: function (next) {
          staleSddmDialog(false, next)
        }
      },
      {
        name: "login: switching managers during a queued SDDM removal",
        wait: 0,
        run: function (next) {
          staleSddmDialog(true, next)
        }
      },
      {
        name: "login: switching to SDDM during greetd removal preserves the SDDM theme",
        wait: 0,
        run: function (next) {
          var alias = systemRoot + "/etc/systemd/system/display-manager.service";
          var legacy = systemRoot + "/usr/share/sddm/themes/foamy-lock";
          var dropin = systemRoot + "/etc/systemd/system/greetd.service.d/99-zz-foamy-lock.conf";
          sh('mkdir -p "$1"; touch "$2"', [legacy, dropin], function () {
            login.refresh()
            waitFor(loginIdle, "both removal targets detected", function () {
              setPublish("hold")
              loginButton("studioLoginRestoreGreetd").clicked()
              find(studio, "studioLoginConfirm").clicked()
              waitFor(function () {
                return readFile(fake + "/publish-held").trim() === "held"
              }, "greetd removal at the password prompt", function () {
                sh('mv "$1" "$1.saved"; ln -s /usr/lib/systemd/system/sddm.service "$1"; touch "$2/publish-go"', [alias, fake], function () {
                  waitFor(loginIdle, "readback under SDDM", function () {
                    expectResult("done", "", FoamyI18n.t("studio.login.result.restore.done", "greetd"))
                    expect(!login.greetd && login.restoreSddm && !login.restoreGreetd, "SDDM remains after removing greetd")
                    sh('test ! -e "$3"; rmdir "$2"; mv -Tf "$1.saved" "$1"', [alias, legacy, dropin], function () {
                      login.refresh()
                      waitFor(loginIdle, "stock greetd selected again", next)
                    })
                  })
                })
              })
            })
          })
        }
      },
      {
        name: "login: without SDDM the section is hidden",
        wait: 0,
        run: function (next) {
          sh('mv "$1/etc/systemd/system/display-manager.service" "$1/etc/systemd/system/dm.away"', [systemRoot], function () {
            login.refresh()
            waitFor(function () {
              return loginIdle() && login.sectionState === "hidden"
            }, "hidden", function () {
              expect(!find(studio.library, "studioSceneLogin").visible && !loginButton("studioLoginCopy").visible, "no row, no buttons")
              studio.askLogin("copy")
              expect(studio.loginAsked === "", "nothing to ask")
              sh('mv "$1/etc/systemd/system/dm.away" "$1/etc/systemd/system/display-manager.service"', [systemRoot], function () {
                login.refresh()
                waitFor(function () {
                  return loginIdle() && login.sectionState === "not-installed"
                }, "shown again", next)
              })
            })
          })
        }
      },
      {
        // Omarchy 4.6 replaced SDDM with greetd's login screen: the page
        // says Lock Studio can't copy to it, offers no Copy, and a copy made
        // while SDDM was in use (its theme folder) can still be removed.
        name: "login: under an unsupported greeter, no Copy, and an SDDM copy left behind can be removed",
        wait: 0,
        run: function (next) {
          sh('mv "$1/etc/greetd/config.toml" "$1/etc/greetd/config.saved"; mkdir -p "$2"; : > "$2/Main.qml"', [systemRoot, systemRoot + "/usr/share/sddm/themes/foamy-lock"], function () {
            login.refresh()
            waitFor(function () {
              return loginIdle() && login.sectionState === "greetd" && login.status.managed.theme
            }, function () {
              return "greetd, the folder there: " + login.sectionState + " " + json(login.status)
            }, function () {
              var row = find(studio.library, "studioSceneLogin")
              var restore = loginButton("studioLoginRestoreSddm")
              expect(row.visible && row.detail === FoamyI18n.t("studio.login.detail.greetd"), "the row: " + row.detail)
              expect(loginText("studioLoginState") === FoamyI18n.t("studio.login.state.greetd") && loginText("studioLoginManaged") === FoamyI18n.t("studio.login.managed"), "the state and the note: " + loginText("studioLoginState"))
              expect(!loginButton("studioLoginCopy").visible && !login.canCopy && restore.visible && restore.enabled, "Remove, no Copy")
              studio.askLogin("copy")
              expect(studio.loginAsked === "", "no copy to ask for")
              restore.clicked()
              var dialog = find(studio, "studioLoginDialog")
              expect(dialog.visible && dialog.body === FoamyI18n.t("studio.login.ask.restore.body") + "\n\n" + FoamyI18n.t("studio.login.ask.root"), "the restore dialog: " + dialog.body)
              captureSizes("studio-login-greetd", function () {
                studio.answerLogin(false)
                confirmLogin("restore-sddm", "ok", function () {
                  expectResult("done", "", FoamyI18n.t("studio.login.result.restore.done", "SDDM"))
                  expect(login.sectionState === "greetd" && !restore.visible && loginText("studioLoginManaged") === "" && loginText("studioLoginState") === FoamyI18n.t("studio.login.state.greetd"), "removed, the page stays: " + login.sectionState)
                  sh('test ! -e "$2"; mv "$1/etc/greetd/config.saved" "$1/etc/greetd/config.toml"', [systemRoot, systemRoot + "/usr/share/sddm/themes/foamy-lock"], function () {
                    login.refresh()
                    waitFor(function () {
                      return loginIdle() && login.sectionState === "not-installed"
                    }, "stock greeter again", next)
                  })
                })
              })
            })
          })
        }
      },
      {
        // The first copy (nothing installed, so no key watch runs): a look
        // applied while the publisher waits at its prompt is compared once
        // the copy is done, not shown as matching.
        name: "login: a look applied during the first copy is compared afresh",
        wait: 0,
        run: function (next) {
          expect(login.sectionState === "not-installed", "nothing installed: " + login.sectionState)
          setPublish("hold")
          studio.askLogin("copy")
          find(studio, "studioLoginConfirm").clicked()
          waitFor(function () {
            return login.step === "publish" && readFile(fake + "/publish-held").trim() === "held"
          }, "the publisher at its prompt", function () {
            var copied = login.job.key
            studio.savedDraft = {
              preset: "foamy",
              background: {
                dim: 0.3
              }
            }
            studio.history = Draft.history(studio.savedDraft)
            expect(login.key !== copied, "the applied look changed during the copy")
            writeFile(fake + "/publish-go", "go\n")
            waitFor(function () {
              return loginIdle() && login.result !== null && login.compareKey === login.key
            }, function () {
              return "a fresh comparison: " + login.sectionState + " " + json(login.result)
            }, function () {
              expect(login.result.outcome === "done" && login.sectionState === "outdated", "out of date, not matching: " + login.sectionState)
              expect(loginText("studioLoginState") === FoamyI18n.t("studio.login.greetd.outdated") && loginText("studioLoginResult") === "", "the old copy isn't shown as current: " + loginText("studioLoginResult"))
              next()
            }, 40000)
          })
        }
      },
      {
        name: "login: one operation at a time; the prompt may wait",
        wait: 0,
        run: function (next) {
          setPublish("slow")
          studio.askLogin("copy")
          find(studio, "studioLoginConfirm").clicked()
          waitFor(function () {
            return login.step === "publish" && readFile(fake + "/publish-pid").trim() !== ""
          }, "the publisher waiting", function () {
            expect(!loginButton("studioLoginCopy").enabled && loginButton("studioLoginCopy").busy, "Copy is busy")
            expect(loginText("studioLoginBusy") === FoamyI18n.t("studio.login.busy.password"), "waiting for the password: " + loginText("studioLoginBusy"))
            expect(!login.requestAction("copy") && !login.requestAction("restore-greetd"), "nothing else starts")
            studio.askLogin("copy")
            expect(studio.loginAsked === "", "no second question")
            login.refresh()
            expect(login.pending && login.op === "copy", "a check waits")
            // Left running: quitting the app must stop it (the harness
            // checks that its process is gone and saw SIGTERM).
            capture("studio-login-busy", next)
          })
        }
      }
    ]
  }

  // --- user presets (R2-2), against the fake: each step a body ---------------
  function userPresetSteps() {
    return [
      {
        name: "user presets: read from shell.json, a bad one skipped",
        wait: 0,
        run: function (next) {
          reset()
          setMode("ok")
          setPresetMode("ok")
          writeEntry({
            userPresets: [
              {
                id: "calm",
                name: "Calm <b>x</b>",
                look: {
                  preset: "zen",
                  background: {
                    dim: 0.6
                  }
                }
              },
              {
                id: "Bad Id",
                name: "x",
                look: {}
              }
            ]
          })
          waitFor(function () {
            return studio.sources.userPresets.length === 1 && studio.sources.userPresetsInvalid === 1
          }, "the presets read", function () {
            studio.presetMenu.open()
            var mine = find(studio.presetMenu, "studioPresetsMine"), builtin = find(studio.presetMenu, "studioPresetsBuiltin")
            var tile = find(studio.presetMenu, "studioUserPreset-calm")
            expect(tile && tile.visible && tile.label === "Calm <b>x</b>", "the user preset is listed")
            expect(mine.mapToItem(null, 0, 0).y < tile.mapToItem(null, 0, 0).y && tile.mapToItem(null, 0, 0).y < builtin.mapToItem(null, 0, 0).y, "Your presets first, then Built-in")
            expect(mine.text === FoamyI18n.t("studio.presets.mine") && builtin.text === FoamyI18n.t("studio.presets.builtin"), "the headings")
            expect(!find(studio.presetMenu, "studioPresetsEmpty").visible, "no empty note")
            expect(studio.presetMenu.cursor === 1, "open on the current built-in preset, after the user one: " + studio.presetMenu.cursor)
            studio.presetMenu.keyPressed(Qt.Key_Up)
            expect(studio.presetMenu.cursor === 0, "Up reaches Your presets: " + studio.presetMenu.cursor)
            studio.presetMenu.keyPressed(Qt.Key_Down)
            expect(studio.presetMenu.cursor === 1, "Down goes back to Built-in")
            studio.presetMenu.keyPressed(Qt.Key_Home)
            capture("studio-user-presets", function () {
              studio.presetMenu.keyPressed(Qt.Key_Return)
              expect(!studio.presetMenu.visible, "picked and closed")
              expectDraft('{"preset":"zen","background":{"dim":0.6},"userPreset":"calm"}')
              var row = find(studio.library, "studioPresetButton")
              expect(row.text === FoamyI18n.t("studio.preset", "Calm <b>x</b>") && row.detail === "", "the row names it: " + row.text)
              expect(studio.linkedPreset && studio.linkedPreset.id === "calm" && !studio.presetChanged, "based on it, unchanged")
              studio.undo()
              expectDraft('{"preset":"foamy"}')
              next()
            })
          })
        }
      },
      {
        name: "user presets: the name question opens again without an old error",
        wait: 0,
        run: function (next) {
          reset()
          studio.commit({
            preset: "corner",
            background: {
              dim: 0.5
            }
          })
          waitFor(settled, "the checker", function () {
            var field = nameField(), save = find(studio, "studioNameSave")
            var expected = FoamyI18n.t("studio.presetName.default", studio.presetLabel("corner"))
            // Typed keys: the selected name goes, and the field is edited.
            studio.apply()
            key(Qt.Key_Backspace)
            expect(field.field.text === "" && field.editing && !save.enabled, "the name cleared: " + json(field.field.text))
            find(studio, "studioNameCancel").clicked()
            expect(studio.nameAsked === "", "cancelled")
            studio.apply()
            expect(studio.nameAsked === "new" && field.field.text === expected && field.error === "" && save.enabled, "asked again after Cancel: " + [json(field.field.text), json(field.error), save.enabled])
            // Enter on an empty name shows why; the question stays.
            key(Qt.Key_Backspace)
            key(Qt.Key_Return)
            expect(studio.nameAsked === "new" && field.error === FoamyI18n.t("studio.presetName.invalid"), "Enter on an empty name: " + json(field.error))
            find(studio, "studioNameCancel").clicked()
            studio.apply()
            expect(field.field.text === expected && field.error === "" && save.enabled, "asked again after a refused Enter: " + [json(field.field.text), json(field.error), save.enabled])
            find(studio, "studioNameCancel").clicked()
            expectDraft('{"preset":"corner","background":{"dim":0.5}}')
            next()
          })
        }
      },
      {
        name: "user presets: Apply on a built-in preset with changes asks for a name",
        wait: 0,
        run: function (next) {
          reset()
          studio.commit({
            preset: "corner",
            background: {
              dim: 0.5
            }
          })
          waitFor(settled, "the checker", function () {
            var before = fakeCalls()
            studio.apply()
            var field = nameField()
            var expected = FoamyI18n.t("studio.presetName.default", studio.presetLabel("corner"))
            expect(studio.nameAsked === "new" && find(studio, "studioNameDialog").visible && studio.questionOpen, "the name question")
            expect(field.field.text === expected, "prefilled: " + field.field.text + " vs " + expected)
            expect(field.field.inputActiveFocus, "the name field has the keyboard")
            expect(find(studio, "studioNamePlain").visible, "Apply without saving is offered")
            // The buttons stay inside the card in every language: side by
            // side when they fit, stacked otherwise.
            var nameButtons = ["studioNameCancel", "studioNamePlain", "studioNameSave"]
            for (var nb = 0; nb < nameButtons.length; nb++) {
              var button = find(studio, nameButtons[nb])
              var row = button.parent
              expect(button.x >= -0.5 && button.x + button.width <= row.width + 0.5 && button.width >= button.implicitWidth - 0.5, nameButtons[nb] + " fits its row: x " + button.x + " w " + button.width + " (wants " + button.implicitWidth + ") of " + row.width)
            }
            field.field.text = "   "
            expect(studio.nameProblem !== "" && !find(studio, "studioNameSave").enabled, "an empty name can't be saved")
            field.field.text = expected
            capture("studio-preset-name", function () {
              expect(studio.appKey(Qt.Key_Escape, Qt.NoModifier, "") && studio.nameAsked === "", "Esc cancels")
              expectDraft('{"preset":"corner","background":{"dim":0.5}}')
              expect(fakeCalls() === before && studio.unapplied, "nothing sent, the draft kept")
              studio.apply()
              nameField().field.text = "  Mine ✓ نمط  "
              find(studio, "studioNameSave").clicked()
              waitFor(savingDone, "the save and apply", function () {
                expect(fakeCalls() - before === 2, (fakeCalls() - before) + " calls")
                var save = fakeCall(fakeCalls() - 1), apply = fakeCall(fakeCalls())
                var item = JSON.parse(save[2])
                expect(save[0] === "foamy.lock" && save[1] === "savePreset" && save.length === 3, "savePreset first: " + json(save))
                expect(item.name === "Mine ✓ نمط" && Layout.userPresetIdError(item.id) === "" && JSON.stringify(item.look) === '{"preset":"corner","background":{"dim":0.5}}', "the item: " + save[2])
                expect(apply[1] === "saveLook" && JSON.parse(apply[2]).userPreset === item.id && JSON.stringify(JSON.parse(apply[2])) === JSON.stringify({
                  preset: "corner",
                  background: {
                    dim: 0.5
                  },
                  userPreset: item.id
                }), "then saveLook with the link: " + apply[2])
                expect(noticeIs("", "ok"), "applied, without words: " + json(studio.notice))
                expect(studio.linkedPreset && studio.linkedPreset.id === item.id && studio.userPresets[0].id === item.id, "the draft is based on it")
                expect(Draft.linkOf(studio.savedDraft) === item.id && !studio.unapplied, "the saved look has the link")
                test.saved.mine = item.id
                next()
              })
            })
          })
        }
      },
      {
        name: "user presets: Apply on a user preset with changes updates it",
        wait: 0,
        run: function (next) {
          studio.commit(Draft.setBackground(studio.draft, "dim", 0.65))
          expect(Draft.linkOf(studio.draft) === test.saved.mine && studio.presetChanged, "an edit keeps the link")
          expect(find(studio.library, "studioPresetButton").detail === FoamyI18n.t("studio.edited"), "edited shows")
          waitFor(settled, "the checker", function () {
            var before = fakeCalls()
            studio.apply()
            expect(studio.nameAsked === "", "no name asked")
            waitFor(savingDone, "the update and apply", function () {
              var save = fakeCall(fakeCalls() - 1)
              var item = JSON.parse(save[2])
              expect(fakeCalls() - before === 2 && item.id === test.saved.mine && item.name === "Mine ✓ نمط" && item.look.background.dim === 0.65, "the same preset, updated: " + save[2])
              expect(fakeCall(fakeCalls())[1] === "saveLook" && studio.userPresets[0].look.background.dim === 0.65, "then applied")
              next()
            })
          })
        }
      },
      {
        name: "user presets: a refused save stops before Apply",
        wait: 0,
        run: function (next) {
          // One refusal: tests/studio-draft.test.cjs tells the preset replies apart.
          var modes = ["write-failed"]
          var round = function (i) {
            if (i === modes.length) {
              setPresetMode("ok")
              next()
              return
            }
            setPresetMode(modes[i])
            studio.commit(Draft.setBackground(studio.draft, "dim", 0.7 + i / 100))
            var saved = studio.savedDraft
            waitFor(settled, "the checker", function () {
              var before = fakeCalls()
              studio.apply()
              waitFor(savingDone, modes[i], function () {
                expect(fakeCalls() - before === 1 && fakeCall(fakeCalls())[1] === "savePreset", modes[i] + ": only savePreset")
                expect(noticeIs(FoamyI18n.t("studio.result." + modes[i]), "error"), modes[i] + ": " + json(studio.notice))
                expect(Draft.same(studio.savedDraft, saved) && studio.unapplied && studio.canApply, modes[i] + ": nothing saved")
                round(i + 1)
              })
            })
          }
          round(0)
        }
      },
      {
        name: "user presets: Save as new",
        wait: 0,
        run: function (next) {
          studio.presetMenu.open()
          find(studio.presetMenu, "studioPresetSaveNew").clicked()
          expect(studio.nameAsked === "copy" && !studio.presetMenu.visible && !find(studio, "studioNamePlain").visible, "the name question, no plain apply")
          expect(nameField().field.text === FoamyI18n.t("studio.presetName.default", "Mine ✓ نمط"), "prefilled: " + nameField().field.text)
          nameField().field.text = "Second"
          var before = fakeCalls()
          // Enter in the field saves.
          nameField().field.accepted()
          waitFor(savingDone, "the save and apply", function () {
            var item = JSON.parse(fakeCall(fakeCalls() - 1)[2])
            expect(fakeCalls() - before === 2 && item.id !== test.saved.mine && item.name === "Second", "a new preset: " + json(item))
            expect(studio.userPresets.length === 3 && studio.userPresets[0].id === item.id && studio.linkedPreset.id === item.id, "first, and the draft is based on it")
            test.saved.second = item.id
            next()
          })
        }
      },
      {
        name: "user presets: rename",
        wait: 0,
        run: function (next) {
          studio.presetMenu.open()
          find(studio.presetMenu, "studioUserPresetRename-" + test.saved.second).clicked()
          expect(studio.nameAsked === "rename" && nameField().field.text === "Second", "rename asks, with the name")
          expect(find(studio, "studioNameSave").text === FoamyI18n.t("studio.presetName.rename"), "the button says rename")
          nameField().field.text = "Zweite"
          var before = fakeCalls()
          find(studio, "studioNameSave").clicked()
          waitFor(savingDone, "the rename", function () {
            var call = fakeCall(fakeCalls())
            expect(fakeCalls() - before === 1 && json(call) === json(["foamy.lock", "renamePreset", test.saved.second, "Zweite"]), "renamePreset: " + json(call))
            expect(noticeIs("", "ok"), "renamed, without words: " + json(studio.notice))
            expect(studio.userPresets[0].name === "Zweite" && find(studio.library, "studioPresetButton").text === FoamyI18n.t("studio.preset", "Zweite"), "the new name shows")
            // F2 on the menu's cursor, and Esc.
            studio.presetMenu.open()
            studio.presetMenu.keyPressed(Qt.Key_Home)
            studio.presetMenu.keyPressed(Qt.Key_F2)
            expect(studio.nameAsked === "rename" && studio.nameTarget === test.saved.second, "F2 renames")
            studio.answerName("cancel")
            expect(fakeCalls() === before + 1, "nothing sent")
            next()
          })
        }
      },
      {
        name: "user presets: delete asks first",
        wait: 0,
        run: function (next) {
          studio.presetMenu.open()
          find(studio.presetMenu, "studioUserPresetDelete-" + test.saved.second).clicked()
          var dialog = find(studio, "studioDeleteDialog")
          expect(studio.deleteAsked === test.saved.second && dialog.visible && find(studio, "studioDeleteCancel").activeFocus, "the question, Cancel first")
          expect(dialog.title === FoamyI18n.t("studio.presets.deleteTitle", "Zweite"), "names it: " + dialog.title)
          var before = fakeCalls()
          expect(studio.appKey(Qt.Key_Escape, Qt.NoModifier, "") && studio.deleteAsked === "" && fakeCalls() === before, "Esc keeps it")
          studio.presetMenu.open()
          studio.presetMenu.keyPressed(Qt.Key_Home)
          studio.presetMenu.keyPressed(Qt.Key_Delete)
          expect(studio.deleteAsked === test.saved.second, "Delete asks too")
          find(studio, "studioDeleteConfirm").clicked()
          waitFor(savingDone, "the delete", function () {
            expect(json(fakeCall(fakeCalls())) === json(["foamy.lock", "deletePreset", test.saved.second]), "deletePreset")
            expect(studio.userPresets.length === 2 && !Layout.findUserPreset(studio.userPresets, test.saved.second), "gone from the list")
            expect(studio.linkedPreset === null && studio.basisLabel === studio.presetLabel("corner"), "the draft keeps its look, without the link")
            next()
          })
        }
      },
      {
        name: "user presets: picking one with changes, and Reset to it",
        wait: 0,
        run: function (next) {
          reset()
          studio.commit({
            preset: "foamy",
            background: {
              dim: 0.5
            }
          })
          studio.requestPreset("user:calm")
          expect(studio.pendingPreset === "user:calm" && !find(studio, "studioPresetKeep").visible && find(studio, "studioPresetReplace").activeFocus, "only replace: " + studio.pendingPreset)
          studio.answerPreset(false)
          expectDraft('{"preset":"zen","background":{"dim":0.6},"userPreset":"calm"}')
          studio.commit(Draft.setBackground(studio.draft, "blur", 0.5))
          studio.requestReset()
          var preset = find(studio, "studioResetPreset")
          expect(preset.enabled && preset.text === FoamyI18n.t("studio.reset.preset", "Calm <b>x</b>"), "Reset offers the user preset: " + preset.text)
          studio.answerReset("preset")
          expectDraft('{"preset":"zen","background":{"dim":0.6},"userPreset":"calm"}')
          // A built-in preset drops the link.
          studio.requestPreset("dock")
          expectDraft('{"preset":"dock"}')
          next()
        }
      },
      {
        name: "user presets: back to the plain entry",
        wait: 0,
        run: function (next) {
          reset()
          writeFile(shellJson, JSON.stringify({
            version: 1,
            plugins: [
              {
                id: "foamy.lock",
                timeFormat: "12h"
              }
            ]
          }) + "\n")
          waitFor(function () {
            return studio.sources.userPresets.length === 0 && studio.sources.userPresetsInvalid === 0
          }, "no presets", function () {
            studio.presetMenu.open()
            expect(find(studio.presetMenu, "studioPresetsEmpty").visible && studio.presetMenu.cursor === 0, "the empty note")
            studio.presetMenu.close()
            next()
          })
        }
      }
    ]
  }

  // Each step: a name, how long to wait before it, and its body, which
  // calls next() when it is done (captures finish asynchronously).
  readonly property var steps: [
    {
      name: "window and focus",
      wait: 0,
      run: function (next) {
        // The harness put the fake omarchy-shell first on PATH (it checks that).
        expect(test.fake !== "", "FOAMY_LOCK_STUDIO_FAKE is set")
        expect(window.title === "Lock Studio", "title " + window.title)
        studio.Window.window.requestActivate()
        // The 1920 × 1080 reference keeps the expected numbers fixed.
        studio.monitorKey = "reference:1920x1080"
        // The draft and the lock's entry read, the wallpaper found, the
        // window active and the first check done: the app as a person meets it.
        waitFor(function () {
          return studio.session === "ready" && studio.sources.configKnown && studio.sources.wallpaperPath !== "" && studio.monitor.width === 1920 && studio.Window.active && !studio.checker.pending
        }, function () {
          return "the app ready: " + json([studio.session, studio.sources.configKnown, studio.sources.wallpaperPath, studio.monitor.width, studio.Window.active, studio.checker.pending])
        }, next)
      }
    },
    {
      name: "no input has the keyboard",
      wait: 0,
      run: function (next) {
        expect(studio.monitor.width === 1920 && studio.monitor.height === 1080, "monitor " + json(studio.monitor))
        var focused = studio.Window.activeFocusItem
        ok("active window " + studio.Window.active + ", focus on " + (focused ? focused.toString() : "nothing"))
        expect(focused === null || focused.cursorPosition === undefined, "a text input has active focus: " + focused)
        var inputs = focusedInputs(studio, [])
        expect(inputs.length === 0, "inputs with active focus: " + inputs)
        expect(canvas.activeFocus, "the canvas should have the keyboard")
        // The desktop, as the lock reads it: the wallpaper and the lock's entry.
        expect(studio.lockSettings.timeFormat === "12h" && view.timeFormat === "12h", "the lock's time format: " + view.timeFormat)
        expect(studio.sources.wallpaperPath.indexOf("wallpaper.png") !== -1 && view.backgroundPath === studio.sources.wallpaperPath, "the Omarchy wallpaper: " + studio.sources.wallpaperPath + " " + studio.sources.wallpaperError)
        expect(!view.inputEnabled && !view.enabled && !view.latchFallback, "the view takes no input and never falls back")
        // Sample data in the app's language, never the user's own.
        expect(view.userName === "sample" && view.userDisplayName !== "" && view.userDisplayName.indexOf("studio.") !== 0 && view.activePlayer.trackTitle !== "" && view.activePlayer.trackTitle.indexOf("studio.") !== 0, "sample data: " + view.userDisplayName + ", " + view.activePlayer.trackTitle)
        next()
      }
    },
    {
      name: "elements drawn",
      wait: 0,
      run: function (next) {
        for (var i = 0; i < Layout.ELEMENTS.length; i++) {
          var name = Layout.ELEMENTS[i]
          // The calendar and the weather start hidden in every preset.
          var shown = name !== "calendar" && name !== "weather"
          var r = view.elementRects[name]
          expect(shown === (r !== undefined), name + " rect " + json(r))
          if (shown)
            expect(r.width > 4 && r.height > 4 && view.elementItem(name).visible, name + " is drawn: " + json(r))
        }
        // The lock's image fits the canvas and fills it on one axis.
        var stage = canvas.stageRect
        expect(stage.x >= 0 && stage.y >= 0 && stage.x + stage.width <= canvas.width + 1 && stage.y + stage.height <= canvas.height + 1, "the image inside the canvas: " + json(stage) + " in " + [canvas.width, canvas.height])
        expect(near(stage.width, canvas.width - 2, 2) || near(stage.height, canvas.height - 2, 2), "the image fills the canvas on one axis: " + json(stage) + " in " + [canvas.width, canvas.height])
        console.info("STUDIO_RECTS " + json(windowRects()))
        capture("studio-idle", next)
      }
    },
    {
      name: "drag to another zone's anchor",
      wait: 0,
      run: function (next) {
        reset()
        expect(canvas.beginMove("media"), "beginMove media")
        var g = canvas.gesture
        var anchor = anchorOf(g, "bottom-end")
        expect(anchor !== null && g.anchors.length === 9, "anchors " + json(g.anchors))
        // 3 view px right of and 2 above the anchor: inside the 8 canvas px.
        var dx = anchor.x + anchor.width / 2 - (g.start.x + g.start.width / 2) + 3
        var dy = anchor.y - g.start.y - 2
        canvas.moveGesture(dx * canvas.zoom, dy * canvas.zoom, Qt.NoModifier)
        var result = canvas.gesture.result
        expect(result.zone === "bottom-end", "zone " + result.zone)
        expect(result.x && result.x.kind === "anchor" && result.y && result.y.kind === "anchor", "snapped " + json(result))
        test.saved.anchor = anchor
        capture("studio-dragging", next)
      }
    },
    {
      name: "drop on the anchor",
      wait: 0,
      run: function (next) {
        canvas.finishGesture()
        expectDraft('{"preset":"foamy","layout":{"media":{"zone":"bottom-end"}}}')
        expect(canvas.liveLook === null && canvas.gesture === null, "the drag is over")
        var r = view.drawnRect("media"), a = test.saved.anchor
        expect(near(r.x, a.x) && near(r.y, a.y), "media sits on the anchor: " + json(r) + " vs " + json(a))
        expect(studio.selected === "media", "selected " + studio.selected)
        next()
      }
    },
    {
      name: "undo and redo",
      wait: 0,
      run: function (next) {
        expect(studio.appKey(Qt.Key_Z, Qt.ControlModifier, ""), "Ctrl+Z")
        expectDraft('{"preset":"foamy"}')
        expect(studio.appKey(Qt.Key_Z, Qt.ControlModifier | Qt.ShiftModifier, ""), "Ctrl+Shift+Z")
        expectDraft('{"preset":"foamy","layout":{"media":{"zone":"bottom-end"}}}')
        studio.undo()
        next()
      }
    },
    {
      name: "Shift-drag skips snapping",
      wait: 0,
      run: function (next) {
        reset()
        canvas.beginMove("status")
        canvas.moveGesture(-32 * inward * canvas.zoom, 47 * canvas.zoom, Qt.ShiftModifier)
        var free = canvas.gesture.result
        expect(free.x === null && free.y === null, "no snap with Shift: " + json(free))
        expect(near(free.rect.x, canvas.gesture.start.x - 32 * inward, 0.01) && near(free.rect.y, canvas.gesture.start.y + 47, 0.01), "free rect " + json(free.rect))
        canvas.finishGesture()
        // 32 px towards the start edge on screen: a negative x either way.
        expectDraft('{"preset":"foamy","layout":{"status":{"offset":{"x":-0.016667,"y":0.043519}}}}')
        // The same move with snapping lands somewhere else.
        reset()
        canvas.beginMove("status")
        canvas.moveGesture(-32 * inward * canvas.zoom, 47 * canvas.zoom, Qt.NoModifier)
        var snapped = canvas.gesture.result
        expect(snapped.x !== null || snapped.y !== null, "the same move snaps without Shift")
        expect(!near(snapped.rect.y, free.rect.y, 0.01) || !near(snapped.rect.x, free.rect.x, 0.01), "snapped " + json(snapped.rect))
        test.saved.snapped = snapped.rect
        test.saved.free = free.rect
        next()
      }
    },
    {
      name: "Shift pressed mid-drag takes effect without moving",
      wait: 0,
      run: function (next) {
        canvas.keyPressed(Qt.Key_Shift, Qt.ShiftModifier)
        var r = canvas.gesture.result
        expect(r.x === null && r.y === null && near(r.rect.x, test.saved.free.x, 0.01) && near(r.rect.y, test.saved.free.y, 0.01), "Shift pressed: " + json(r))
        canvas.keyReleased(Qt.Key_Shift, Qt.NoModifier)
        r = canvas.gesture.result
        expect(near(r.rect.x, test.saved.snapped.x, 0.01) && near(r.rect.y, test.saved.snapped.y, 0.01), "Shift released: " + json(r))
        canvas.cancelGesture()
        expectDraft('{"preset":"foamy"}')
        next()
      }
    },
    {
      name: "Alt holds the axis",
      wait: 0,
      run: function (next) {
        canvas.beginMove("media")
        var start = canvas.gesture.start
        canvas.moveGesture(10 * inward * canvas.zoom, 0, Qt.AltModifier)
        canvas.moveGesture(90 * inward * canvas.zoom, -70 * canvas.zoom, Qt.AltModifier | Qt.ShiftModifier)
        var r = canvas.gesture.result.rect
        expect(r.y === start.y && near(r.x, start.x + 90 * inward, 0.01), "held to x: " + json(r))
        canvas.cancelGesture()
        next()
      }
    },
    {
      name: "the password field never reaches the top third",
      wait: 0,
      run: function (next) {
        reset()
        canvas.beginMove("password")
        var zones = canvas.gesture.anchors.map(function (a) {
          return a.zone
        })
        expect(zones.join() === Layout.PASSWORD_ZONES.join(), "password anchors " + zones)
        canvas.moveGesture(0, -900 * canvas.zoom, Qt.NoModifier)
        var r = canvas.gesture.result
        expect(r.rect.y >= 1080 / 3 && Layout.PASSWORD_ZONES.indexOf(r.zone) !== -1, "dragged up: " + json(r))
        canvas.finishGesture()
        var item = studio.look.elements.password
        expect(Layout.PASSWORD_ZONES.indexOf(item.zone) !== -1, "zone " + item.zone)
        expect(Draft.parse(studio.draft).valid, "the lock accepts it: " + json(studio.draft))
        next()
      }
    },
    {
      name: "the field's drop holds on the lock",
      wait: 0,
      run: function (next) {
        // The view settles its geometry on a timer after the drop.
        waitFor(function () {
          return !view.geometryPending
        }, "the view's geometry check", function () {
          expect(view.drawnRect("password").y >= 1080 / 3, "field top " + view.drawnRect("password").y)
          var problem = view.geometryProblem()
          expect(problem !== "password-high" && problem !== "password-offscreen", "problem " + problem)
          ok("password dropped as " + json(studio.draft))
          next()
        })
      }
    },
    {
      name: "corner handles scale",
      wait: 0,
      run: function (next) {
        reset()
        studio.selected = "clock"
        var start = view.drawnRect("clock")
        expect(canvas.beginResize({
          x: 1,
          y: 1
        }), "beginResize")
        canvas.moveGesture(start.width * 0.21 * canvas.zoom, 0, Qt.NoModifier)
        expect(canvas.gesture.scale === 1.2, "snapped scale " + canvas.gesture.scale)
        canvas.moveGesture(start.width * 0.23 * canvas.zoom, 0, Qt.ShiftModifier)
        expect(!near(canvas.gesture.scale * 20, Math.round(canvas.gesture.scale * 20), 0.001), "free scale " + canvas.gesture.scale)
        canvas.finishGesture()
        expectDraft('{"preset":"foamy","layout":{"clock":{"scale":1.25}}}')
        next()
      }
    },
    {
      name: "keyboard edits",
      wait: 0,
      run: function (next) {
        reset()
        studio.selected = "media"
        var towards = rtl ? Qt.Key_Left : Qt.Key_Right
        canvas.keyPressed(towards, Qt.NoModifier)
        var offset = studio.look.elements.media.offset
        expect(offset && near(offset.x * 1920, 22.5, 1) && offset.y === 0, "arrow: " + json(studio.draft))
        canvas.keyPressed(Qt.Key_Up, Qt.ShiftModifier)
        expect(Math.round(studio.look.elements.media.offset.y * 1080) === -1, "Shift+arrow: " + json(studio.draft))
        canvas.keyPressed(towards, Qt.ControlModifier)
        expectDraft('{"preset":"foamy","layout":{"media":{"zone":"bottom-center","order":2}}}')
        canvas.keyPressed(Qt.Key_Plus, Qt.NoModifier)
        expect(studio.look.elements.media.scale === 1.05, "+ " + json(studio.draft))
        canvas.keyPressed(Qt.Key_Delete, Qt.NoModifier)
        expect(studio.look.elements.media.hidden === true, "Delete hides")
        studio.selected = "password"
        var before = Draft.stable(studio.draft)
        canvas.keyPressed(Qt.Key_Delete, Qt.NoModifier)
        expect(Draft.stable(studio.draft) === before, "the field can't be hidden")
        canvas.keyPressed(Qt.Key_Up, Qt.ControlModifier)
        canvas.keyPressed(Qt.Key_Up, Qt.ControlModifier)
        expect(studio.look.elements.password.zone === "middle-center", "Ctrl+Up stops at the middle row: " + studio.look.elements.password.zone)
        studio.appKey(Qt.Key_BracketRight, Qt.NoModifier, "]")
        expect(studio.selected === "media", "] selects the next module: " + studio.selected)
        studio.appKey(Qt.Key_BracketLeft, Qt.NoModifier, "[")
        expect(studio.selected === "password", "[ selects the previous module")
        var undos = 0
        while (Draft.canUndo(studio.history)) {
          studio.appKey(Qt.Key_Z, Qt.ControlModifier, "")
          undos++
        }
        expect(undos === 6, "undo steps " + undos)
        expectDraft('{"preset":"foamy"}')
        next()
      }
    },
    {
      name: "preview states",
      wait: 0,
      run: function (next) {
        studio.previewState = "typing"
        expect(view.passwordText.length > 0 && view.showPassword, "typing")
        var states = find(studio, "studioStates")
        var field = view.elementItem("password")
        function offset() {
          return field.mapToItem(field.parent, 0, 0).x - field.x
        }
        function simulate(then) {
          states.picked("wrong")
          expect(view.errorState && view.failedAttempts === 1, "wrong password")
          waitFor(function () {
            return Math.abs(offset()) > 0.5
          }, "the simulated rejection to move the field", function () {
            waitFor(function () {
              return Math.abs(offset()) < 0.01
            }, "the field to settle", then)
          })
        }
        simulate(function () {
          simulate(function () {
            capture("studio-wrong-password", next)
          })
        })
      }
    },
    {
      name: "no media",
      wait: 0,
      run: function (next) {
        studio.previewState = "noMedia"
        expect(view.elementRects.media === undefined && !view.hasMedia, "no media")
        studio.previewState = "idle"
        next()
      }
    },
    {
      name: "samples: never the user's own, the checker's the widest",
      wait: 0,
      run: function (next) {
        reset()
        // No PipeWire, Bluetooth or Hyprland connection of the view's own:
        // sample readings, and a made-up place.
        expect(view.liveSources === false && view.hasVolume && view.hasBluetooth && view.bluetoothEnabled && view.keyboardLayout === FoamyI18n.t("studio.sample.keyboard"), "sample status readings")
        expect(view.weather && view.weather.location === FoamyI18n.t("studio.sample.place") && view.weather.condition === FoamyI18n.t("studio.sample.condition") && Model.weatherFresh(view.weather, Date.now()), "sample weather: " + json(view.weather))
        studio.commit({
          preset: "foamy",
          layout: {
            status: {
              items: Layout.STATUS_ITEMS
            },
            weather: {
              hidden: false,
              details: "full",
              location: true
            }
          }
        })
        expect(view.elementRects.weather !== undefined && find(view, "weatherLocation").text === FoamyI18n.t("studio.sample.place"), "the weather shows on the canvas, at the sample place")
        for (var i = 0; i < 5; i++) {
          var part = find(view, Layout.STATUS_ITEMS[i] + "Status")
          if (Layout.STATUS_ITEMS[i] !== "battery")
            expect(part && part.visible, Layout.STATUS_ITEMS[i] + " shows")
        }
        // A hidden view (the probe) measures what the canvas draws.
        for (var n = 0; n < 2; n++) {
          var name = ["status", "weather"][n]
          var zone = studio.look.elements[name].zone
          var anchors = canvas.measureAnchors(name), drawn = view.drawnRect(name), anchor = null
          for (var a = 0; a < anchors.length; a++)
            if (anchors[a].zone === zone)
              anchor = anchors[a]
          expect(near(anchor.x, drawn.x, 0.5) && near(anchor.width, drawn.width, 0.5) && near(anchor.height, drawn.height, 0.5), name + ": the probe " + json(anchor) + " vs the canvas " + json(drawn))
        }
        // The checker's views: the widest samples, every status item read.
        var checked = 0
        for (var c = 0; c < studio.checker.children.length; c++) {
          var check = studio.checker.children[c]
          if (check.widest === undefined)
            continue
          checked++
          expect(check.widest, "a checker view without the widest samples")
          // At the canvas's size, the checker's weather is wider than what
          // the canvas draws: it checks the worst case.
          var weatherWidth = check.elementRects.weather ? check.elementRects.weather.width : 0
          if (check.width === 1920)
            expect(weatherWidth > view.elementRects.weather.width, "the weather wider than the canvas's: " + weatherWidth + " vs " + view.elementRects.weather.width)
        }
        expect(checked === studio.checker.viewCount && checked >= 2, "checker views " + checked)
        // With every item the status reaches its width limit on both. One
        // item at a time, each item with a widest sample has a reading in
        // every checker view (asleep, the checker reads no /proc: it is
        // handed the readings), and the checker's status is at least as
        // wide as the canvas's; wider where the sample is longer.
        var sampled = ["volume", "bluetooth", "keyboard", "uptime", "load", "memory"]
        for (var w = 0; w < sampled.length; w++) {
          var item = sampled[w]
          studio.commit({
            preset: "foamy",
            layout: {
              status: {
                items: [item]
              }
            }
          })
          var canvasWidth = view.elementRects.status ? view.elementRects.status.width : 0
          var wideViews = 0
          for (var d = 0; d < studio.checker.children.length; d++) {
            var wide = studio.checker.children[d]
            if (wide.widest === undefined)
              continue
            var part = find(wide, item + "Status")
            // The checker's views are never drawn, so `shown`, not visible.
            var reading = part ? partReading(part) : ""
            expect(part && part.shown && reading !== "", item + ": no reading in the checker's " + wide.width + " × " + wide.height + " view: " + json({
              found: !!part,
              shown: !!part && part.shown,
              reading: reading
            }))
            if (wide.width !== 1920)
              continue
            var statusWidth = wide.elementRects.status ? wide.elementRects.status.width : 0
            var longer = item === "volume" || item === "keyboard"
            expect(longer ? statusWidth > canvasWidth : statusWidth >= canvasWidth, item + ": the checker's status " + statusWidth + " vs the canvas's " + canvasWidth)
            wideViews++
          }
          expect(wideViews >= 1, item + ": no checker view 1920 wide")
        }
        next()
      }
    },
    {
      name: "problems on every size",
      wait: 0,
      run: function (next) {
        reset()
        // The status moved onto the clock: an overlap everywhere.
        studio.commit({
          preset: "foamy",
          layout: {
            status: {
              offset: {
                x: -0.4,
                y: 0.07
              }
            }
          }
        })
        studio.selected = "status"
        waitFor(function () {
          return !studio.checker.pending
        }, "the checker", function () {
          var problems = studio.checker.problems
          expect(problems.length >= 1, "problems: " + json(problems))
          var shown = null
          for (var i = 0; i < problems.length; i++)
            if (problems[i].key === studio.monitor.key)
              shown = problems[i]
          expect(shown && shown.code === "element-overlap" && shown.names.indexOf("status") !== -1, "on the canvas: " + json(shown))
          expect(json(canvas.problemNames) === json(shown.names), "outlined " + json(canvas.problemNames))
          // An overlap on every size: the connected screen's blocks Apply.
          expect(problems.some(function (p) {
            return !p.reference
          }) && studio.applyBlocked && !studio.canApply && !find(studio, "studioApply").enabled, "a connected screen's problem blocks Apply")
          ok("checker: " + studio.checker.viewCount + " views, check " + studio.checker.lastCheckMs + " ms; " + studio.problemText(shown))
          capture("studio-problem", next)
        })
      }
    },
    {
      name: "shortcuts open",
      wait: 0,
      run: function (next) {
        reset()
        // The previous step's problem goes once the checker has run again.
        waitFor(function () {
          return !studio.checker.pending && studio.checker.problems.length === 0
        }, function () {
          return "the checker cleared: " + json(studio.checker.problems)
        }, function () {
          expect(studio.appKey(Qt.Key_Question, Qt.ShiftModifier, "?") && studio.shortcutsOpen, "? opens the shortcuts")
          capture("studio-shortcuts", next)
        })
      }
    },
    {
      name: "shortcuts close",
      wait: 0,
      run: function (next) {
        expect(studio.appKey(Qt.Key_Escape, Qt.NoModifier, "") && !studio.shortcutsOpen, "Esc closes them")
        next()
      }
    },
    {
      name: "F6 moves between panes",
      wait: 0,
      run: function (next) {
        studio.selected = "clock"
        canvas.forceActiveFocus()
        var order = []
        for (var i = 0; i < 4; i++) {
          studio.appKey(Qt.Key_F6, Qt.NoModifier, "")
          for (var p = 0; p < studio.panes.length; p++)
            if (studio.panes[p].activeFocus)
              order.push(p)
        }
        expect(order.join() === "2,3,0,1" && canvas.activeFocus, "panes in turn: " + order + ", back on the canvas " + canvas.activeFocus)
        studio.appKey(Qt.Key_F6, Qt.ShiftModifier, "")
        expect(studio.panes[0].activeFocus, "Shift+F6 goes back")
        var focused = studio.Window.activeFocusItem
        expect(focused && focused.cursorPosition === undefined, "never a text input: " + focused)
        canvas.forceActiveFocus()
        next()
      }
    },
    {
      name: "inspector: style, size, opacity",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("clock")
        var styles = find(studio.inspector, "studioStyles")
        expect(styles && styles.visible && styles.options.length === Layout.STYLES.clock.length, "clock style tiles " + (styles ? styles.options : ""))
        // The cursor walks on screen: towards the end is Right, or Left right to left.
        styles.forceActiveFocus()
        styles.step(inward, 0)
        expect(styles.cursor === 1, "the cursor moved to the next tile: " + styles.cursor)
        styles.choose(styles.cursor)
        expectDraft('{"preset":"foamy","layout":{"clock":{"style":"bold"}}}')
        var size = find(studio.inspector, "studioSize")
        size.stepBy(4)
        expectDraft('{"preset":"foamy","layout":{"clock":{"style":"bold","scale":1.2}}}')
        // A drag shows live and commits once.
        var steps = studio.history.past.length
        size.moved(1.5)
        expect(studio.previewDraft !== null && Draft.same(studio.look.elements.clock.scale, 1.2) && view.look.elements.clock.scale === 1.5, "the drag shows on the canvas only: " + json(view.look.elements.clock))
        size.moved(1.6)
        size.committed(1.6)
        expect(studio.previewDraft === null && studio.history.past.length === steps + 1, "one undo step for a drag")
        expect(studio.look.elements.clock.scale === 1.6, "scale " + studio.look.elements.clock.scale)
        var opacity = find(studio.inspector, "studioOpacity")
        opacity.committed(0.55)
        expect(studio.look.elements.clock.opacity === 0.55, "opacity " + json(studio.look.elements.clock))
        expect(!find(studio.inspector, "studioGlass").visible, "the bold clock has no glass")
        // The field keeps to its limits.
        studio.selectModule("password")
        expect(!find(studio.inspector, "studioShown").visible, "the field can't be hidden")
        find(studio.inspector, "studioOpacity").committed(0.4)
        expect(studio.look.elements.password.opacity === 0.7, "the field's opacity floor: " + studio.look.elements.password.opacity)
        expect(find(studio.inspector, "studioSize").from === 0.85, "the field's scale floor")
        next()
      }
    },
    {
      name: "inspector: glass, zone, offset, screens, shown",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("media")
        var glass = find(studio.inspector, "studioGlass")
        expect(glass.visible && glass.value === 1, "the media card's glass, from the look: " + glass.value)
        glass.committed(0.4)
        expectDraft('{"preset":"foamy","layout":{"media":{"glass":0.4}}}')
        // No per-part reset (round 4): undo brings the look's glass back.
        expect(find(studio.inspector, "studioGlassReset") === null && find(studio.inspector, "studioResetPosition") === null && find(studio.inspector, "studioItemsReset") === null, "no per-part reset buttons")
        studio.undo()
        expectDraft('{"preset":"foamy"}')
        var zones = find(studio.inspector, "studioZones")
        zones.picked("bottom-end")
        expectDraft('{"preset":"foamy","layout":{"media":{"zone":"bottom-end"}}}')
        // Offsets in grid steps (22.5 px at 1080): X towards the reading end.
        var x = find(studio.inspector, "studioOffsetX"), y = find(studio.inspector, "studioOffsetY")
        x.committed(-2)
        y.committed(-1)
        expectDraft('{"preset":"foamy","layout":{"media":{"zone":"bottom-end","offset":{"x":-0.023437,"y":-0.02037}}}}')
        expect(x.value === -2 && x.detail === FoamyI18n.t("studio.px", FoamyI18n.number(-45, 0)), "X shows " + x.value + " (" + x.detail + ")")
        expect(near(view.drawnRect("media").y, view.reservedRect("media").y - 22, 0.5), "moved up 22 px")
        studio.undo()
        studio.undo()
        expectDraft('{"preset":"foamy","layout":{"media":{"zone":"bottom-end"}}}')
        find(studio.inspector, "studioScreens").picked("primary")
        expect(studio.look.elements.media.screens === "primary", "screens " + json(studio.draft))
        // The field: never into the top row, and the fields keep it below the top third.
        studio.selectModule("password")
        zones = find(studio.inspector, "studioZones")
        expect(!zones.usable("top-center") && zones.usable("middle-center"), "the field's zones")
        zones.forceActiveFocus()
        zones.cursor = 4
        zones.step(0, -1)
        expect(zones.cursor === 4, "the cursor skips the top row: " + zones.cursor)
        find(studio.inspector, "studioOffsetY").committed(-40)
        expect(view.drawnRect("password").y >= 1080 / 3, "the field stays below the top third: " + json(view.drawnRect("password")))
        expect(!find(studio.inspector, "studioScreens").visible || !find(studio.inspector, "studioScreens").parent.visible, "the field takes no screens")
        // Shown: the calendar comes on and goes off again, one step each.
        studio.selectModule("calendar")
        var shown = find(studio.inspector, "studioShown")
        expect(shown.visible && !shown.checked, "the calendar is hidden")
        shown.toggled()
        expect(studio.look.elements.calendar.hidden === false && view.elementRects.calendar !== undefined, "shown on the canvas")
        studio.selectModule("media")
        capture("studio-inspector", next)
      }
    },
    {
      name: "inspector: every edit is one undo step",
      wait: 0,
      run: function (next) {
        var undos = 0
        while (Draft.canUndo(studio.history)) {
          studio.undo()
          undos++
        }
        expect(undos === 4, "undo steps " + undos)
        expectDraft('{"preset":"foamy"}')
        next()
      }
    },
    {
      name: "inspector: a number field takes the keys with the value it shows",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("media")
        var x = find(studio.inspector, "studioOffsetX")
        var editor = find(x, "studioStepInput")
        expect(editor.Accessible.role === Accessible.SpinBox, "the focused number exposes spin actions and a value")
        editor.forceActiveFocus()
        key(Qt.Key_2)
        key(Qt.Key_Return)
        expect(x.value === 2, "entered: " + x.value)
        // The keys go elsewhere; then Undo moves the card back.
        canvas.forceActiveFocus()
        find(studio, "studioUndo").clicked()
        expect(x.value === 0 && editor.text === x.format(0), "undone: " + json(editor.text))
        // Back in the field, typing starts from what it shows.
        editor.forceActiveFocus()
        expect(editor.text === x.format(0) && editor.selectedText === editor.text, "the field takes the keys with " + json(editor.text) + ", selected " + json(editor.selectedText))
        key(Qt.Key_1)
        key(Qt.Key_Return)
        expect(x.value === 1, "a new number replaces it: " + json(editor.text))
        canvas.forceActiveFocus()
        next()
      }
    },
    {
      name: "inspector: exact numeric values, fine steps and inline editing",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("media")
        const x = find(studio.inspector, "studioOffsetX")
        const editor = x.nextItemInFocusChain()
        expect(editor.Accessible.name === x.name && editor.Accessible.role === Accessible.SpinBox, "Tab reaches the named spin box")
        editor.forceActiveFocus()
        key(Qt.Key_7)
        key(Qt.Key_A, Qt.ControlModifier)
        key(Qt.Key_0)
        // Both owners show zero. Undo must not bring the previous owner's 7 back.
        studio.selectModule("clock")
        editor.forceActiveFocus()
        key(Qt.Key_Z, Qt.ControlModifier)
        expect(editor.text === x.format(0), "a new owner clears local undo even at the same value")
        key(Qt.Key_Tab)
        expect(x.value === 0 && !Draft.canUndo(studio.history), "the previous module's uncommitted draft was discarded")
        studio.selectModule("media")
        editor.forceActiveFocus()
        editor.value = 2
        expect(x.value === 2, "direct value committed to the draft")
        editor.value = editor.to + 1
        expect(x.value === 2 && editor.value === 2, "out of range leaves the committed value")
        key(Qt.Key_Up, Qt.ShiftModifier)
        expect(x.value === 2.1, "one tenth with Shift+Up: " + x.value)
        key(Qt.Key_PageUp)
        expect(x.value === 7.1, "five steps with Page Up: " + x.value)
        key(Qt.Key_1)
        key(Qt.Key_Comma)
        key(Qt.Key_5)
        key(Qt.Key_Left)
        key(Qt.Key_Backspace)
        key(Qt.Key_Period)
        key(Qt.Key_Tab)
        expect(x.value === 1.5 && !editor.activeFocus, "decimal edit committed on Tab: " + x.value)
        editor.forceActiveFocus()
        key(Qt.Key_9)
        key(Qt.Key_Escape)
        expect(editor.text === x.format(1.5), "Escape restored the value")
        const localized = FoamyI18n.number(3.5, 1)
        writeFile(fake + "/numeric-clipboard", localized)
        key(Qt.Key_V, Qt.ControlModifier)
        waitFor(function () {
          return editor.text === localized
        }, "bounded numeric paste", function () {
          key(Qt.Key_Return)
          expect(x.value === 3.5, "pasted decimal commits")
          // Subsequent clipboard tests use the original oversized offer.
          writeFile(fake + "/numeric-clipboard", "")
          canvas.forceActiveFocus()
          next()
        }, 5000)
      }
    },
    {
      name: "inspector: invalid drafts survive Enter and Tab and invalid paste is atomic",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("media")
        const x = find(studio.inspector, "studioOffsetX")
        const editor = x.nextItemInFocusChain()
        editor.forceActiveFocus()
        key(Qt.Key_9)
        key(Qt.Key_9)
        key(Qt.Key_9)
        key(Qt.Key_Return)
        const range = FoamyI18n.t("studio.number.range", [x.format(x.from), x.format(x.to), x.format(x.stepSize)])
        const alert = shownText(x, range)
        expect(x.value === 0 && editor.text === "999" && alert && alert.Accessible.role === Accessible.AlertMessage, "keep the invalid draft with the accepted range")
        const bounds = alert.mapToItem(studio.inspector, 0, 0)
        expect(bounds.x >= 0 && bounds.x + alert.width <= studio.inspector.width && !alert.truncated, "the whole range fits beside its field")
        windowSize(1100, 680, function () {
          canvas.forceActiveFocus()
          editor.forceActiveFocus()
          key(Qt.Key_9)
          key(Qt.Key_9)
          key(Qt.Key_9)
          key(Qt.Key_Return)
          waitFor(function () {
            const bottom = alert.mapToItem(studio, 0, alert.height).y
            return bottom <= studio.height && bottom >= alert.height
          }, "the whole range to scroll into view in a narrow inspector", function () {
            windowSize(0, 0, checkCorrection)
          }, 5000)
        })
        function checkCorrection() {
          key(Qt.Key_Tab)
          expect(!editor.activeFocus && editor.text === "999" && shownText(x, range), "Tab leaves the draft available for correction")
          editor.forceActiveFocus()
          key(Qt.Key_3)
          expect(!shownText(x, range), "a correction clears the range alert")
          key(Qt.Key_Return)
          expect(x.value === 3, "corrected draft applies")
          key(Qt.Key_A, Qt.ControlModifier)
          const before = editor.selectedText
          writeFile(fake + "/numeric-clipboard", "1.2.3")
          key(Qt.Key_V, Qt.ControlModifier)
          waitFor(function () {
            return shownText(x, range) !== null
          }, "malformed paste to report the range", function () {
            expect(editor.text === before && editor.selectedText === before && x.value === 3, "the rejected paste preserves the selection, draft and value")
            key(Qt.Key_Minus)
            key(Qt.Key_Return)
            expect(editor.text === "-" && shownText(x, range), "incomplete sign stays editable")
            key(Qt.Key_Escape)
            expect(editor.text === x.format(3) && !shownText(x, range), "Escape clears the invalid draft")
            writeFile(fake + "/numeric-clipboard", "")
            canvas.forceActiveFocus()
            next()
          }, 5000)
        }
      }
    },
    {
      name: "inspector: correcting X after committing Y keeps the same module's draft",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("media")
        const x = find(studio.inspector, "studioOffsetX")
        const y = find(studio.inspector, "studioOffsetY")
        const editor = x.nextItemInFocusChain()
        editor.forceActiveFocus()
        key(Qt.Key_Minus)
        key(Qt.Key_Return)
        y.nextItemInFocusChain().forceActiveFocus()
        key(Qt.Key_1)
        key(Qt.Key_Return)
        editor.forceActiveFocus()
        expect(y.value === 1 && x.value === 0 && editor.text === "-" && editor.Accessible.description.includes(x.format(x.to)), "editing Y must preserve X's draft and range on return: " + json([y.value, x.value, editor.text, editor.Accessible.description, x.format(x.to)]))
        key(Qt.Key_1)
        key(Qt.Key_Return)
        expect(x.value === 1, "the retained X draft can be corrected")
        key(Qt.Key_Minus)
        key(Qt.Key_Return)
        studio.selectModule("clock")
        studio.selectModule("media")
        expect(editor.text === x.format(1), "switching modules discards uncommitted text")
        key(Qt.Key_Minus)
        key(Qt.Key_Return)
        studio.requestReset()
        studio.answerReset("preset")
        expect(editor.text === x.format(x.value), "resetting the whole look clears the draft")
        next()
      }
    },
    {
      name: "shapes: a numeric draft follows its shape and units across other edits",
      wait: 0,
      run: function (next) {
        reset()
        const shape = Layout.template("sheet")[0]
        studio.commit({
          preset: "foamy",
          background: {
            shapes: [shape, Draft.copy(shape)]
          }
        })
        studio.selectShape(0)
        const page = studio.scenePage
        const size = find(page, "studioShapeSize-min")
        const editor = find(size, "studioStepInput")
        function invalidSize() {
          editor.forceActiveFocus()
          key(Qt.Key_A, Qt.ControlModifier)
          key(Qt.Key_Minus)
          key(Qt.Key_Return)
          expect(editor.text === "-", "invalid size remains editable")
        }
        invalidSize()
        const inset = find(page, "studioShapeInset").nextItemInFocusChain()
        inset.forceActiveFocus()
        key(Qt.Key_2)
        key(Qt.Key_Return)
        editor.forceActiveFocus()
        expect(editor.text === "-" && page.shapeValue("inset") === 2, "another property on the same shape preserves the draft")
        // The two panels have equal minimum sizes. Moving the other panel
        // into this slot leaves the selection index and unit unchanged.
        page.moveShape(1, 0)
        expect(studio.selectedShape === 0 && editor.text === size.format(size.value), "reordering resets the equal-valued replacement")
        invalidSize()
        page.removeShape(0)
        expect(studio.selectedShape === 0 && editor.text === size.format(size.value), "removal resets a replacement in the same slot")
        page.setBound("min", "px", 30)
        invalidSize()
        page.setBound("min", "screen", 30)
        expect(size.value === 30 && editor.text === size.format(30), "changing units at the same number resets the edit")
        invalidSize()
        studio.history = Draft.history(studio.draft)
        expect(editor.text === size.format(30), "replacing the whole look at the same value resets the edit")
        canvas.forceActiveFocus()
        next()
      }
    },
    {
      name: "inspector: a refused paste into a number field says why until the next edit",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("media")
        var x = find(studio.inspector, "studioOffsetX")
        var editor = find(x, "studioStepInput")
        var why = FoamyI18n.t("Clipboard text is too large or contains invalid characters.")
        expect(shownText(studio.inspector, why) === null, "nothing said before a paste")
        // The harness's clipboard holds more than a paste may take.
        editor.forceActiveFocus()
        key(Qt.Key_V, Qt.ControlModifier)
        waitFor(function () {
          return shownText(x, why) !== null
        }, "the number field to say why the paste was refused", function () {
          var said = shownText(x, why)
          var place = said.mapToItem(studio.inspector, 0, 0)
          expect(said.Accessible.role === Accessible.AlertMessage && place.y >= editor.mapToItem(studio.inspector, 0, editor.height).y, "an alert under the field")
          expect(place.x >= 0 && place.x + said.width <= studio.inspector.width && said.width > 0 && !said.truncated, "inside the inspector: " + json([place.x, said.width, studio.inspector.width]))
          expect(editor.text === x.format(0) && editor.activeFocus, "the field keeps its text: " + json(editor.text))
          expectDraft('{"preset":"foamy"}')
          capture("studio-paste-refused", function () {
            key(Qt.Key_1)
            expect(shownText(x, why) === null, "gone at the next edit")
            key(Qt.Key_Escape)
            canvas.forceActiveFocus()
            expectDraft('{"preset":"foamy"}')
            next()
          })
        }, 5000)
      }
    },
    {
      name: "inspector: an Undo clicked after Enter stays when the number field loses the keys",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("media")
        var x = find(studio.inspector, "studioOffsetX")
        var editor = find(x, "studioStepInput")
        editor.forceActiveFocus()
        key(Qt.Key_2)
        key(Qt.Key_Return)
        expect(x.value === 2 && editor.activeFocus, "entered, the keys still in the field: " + x.value)
        // A click on the toolbar's Undo leaves the keys in the field.
        click(find(studio, "studioUndo"))
        expect(x.value === 0 && editor.activeFocus, "undone, the keys still in the field: " + x.value)
        expect(editor.text === x.format(0), "the field shows the undone value: " + json(editor.text))
        key(Qt.Key_Tab)
        expect(!editor.activeFocus, "Tab takes the keys out of the field")
        expect(Draft.same(studio.history.present, studio.draft) && Draft.canRedo(studio.history), "the Undo stays, Redo kept: " + json(studio.history.present))
        expectDraft('{"preset":"foamy"}')
        canvas.forceActiveFocus()
        next()
      }
    },
    {
      name: "inspector: every style has a drawing",
      wait: 0,
      run: function (next) {
        reset()
        for (var name in Layout.STYLES) {
          studio.selectModule(name)
          var tiles = find(studio.inspector, "studioStyles")
          expect(tiles.options.length === Layout.STYLES[name].length, name + " tiles")
          for (var i = 0; i < Layout.STYLES[name].length; i++) {
            var style = Layout.STYLES[name][i]
            var tile = find(tiles, "studioTile-" + style)
            var art = tile ? tile.children[0] : null
            expect(art && art.known === true && art.styleName === style, name + ":" + style + " has its own drawing")
            expect(tile.Accessible.name === FoamyI18n.t("studio.style." + style), name + ":" + style + " named " + tile.Accessible.name)
          }
        }
        studio.selectModule("date")
        capture("studio-date-styles", function () {
          studio.selectModule("calendar")
          capture("studio-calendar-styles", function () {
            studio.selectModule("weather")
            // The tiles' icons are images: let them load.
            var shown = Date.now()
            waitFor(function () {
              return Date.now() - shown > 400
            }, "the icons", function () {
              capture("studio-weather-styles", next)
            })
          })
        })
      }
    },
    // Cover art: the lock screen's setting through the lock's setCoverArt
    // (the fake omarchy-shell records it; the setting comes back through
    // shell.json), and the look's own media.artwork.
    {
      name: "inspector: the media's cover",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("media")
        var cover = find(studio.inspector, "studioCoverArt"), note = find(studio.inspector, "studioCoverArtNote")
        expect(cover.visible && cover.value === "player" && cover.options.length === 3 && cover.options.map(function (o) {
          return o.value
        }).join() === "off,player,spotify" && cover.options[2].label === FoamyI18n.t("studio.coverArt.spotify"), "the cover art choice: " + json(cover.options) + " " + cover.value)
        expect(note.text === FoamyI18n.t("studio.coverArt.note.player") + " " + FoamyI18n.t("studio.coverArt.setting"), "the note: " + note.text)
        var calls = fakeCalls()
        cover.select("spotify")
        expect(studio.notice && studio.notice.kind === "busy", "saving")
        waitFor(savingDone, "setCoverArt", function () {
          expect(fakeCalls() === calls + 1 && fakeCall(calls + 1).join(" ") === "foamy.lock setCoverArt spotify", "the call: " + fakeCall(calls + 1))
          expect(studio.notice.kind === "ok" && studio.notice.text === "", "saved, without words: " + json(studio.notice))
          expect(Draft.same(studio.draft, {
            preset: "foamy"
          }) && !Draft.canUndo(studio.history), "a setting, not the look")
          // The lock writes shell.json; the app reads it back.
          writeEntry({
            artworkHosts: ["i.scdn.co"]
          })
          waitFor(function () {
            return cover.value === "spotify"
          }, "spotify read back", function () {
            expect(note.text.indexOf("i.scdn.co") !== -1, "the privacy note: " + note.text)
            writeEntry({
              artworkHosts: ["images.example.com"]
            })
            waitFor(function () {
              return cover.value === "custom"
            }, "custom hosts", function () {
              expect(cover.options.length === 4 && cover.options[3].label === FoamyI18n.t("studio.coverArt.custom"), "custom listed")
              calls = fakeCalls()
              cover.select("custom")
              expect(fakeCalls() === calls && !studio.sources.coverArtBusy, "custom writes nothing")
              // A refused pick shows the lock's setting again at once.
              writeFile(fake + "/cover-mode", "locked\n")
              cover.select("off")
              expect(cover.shownValue === "off", "the pick shows while it saves: " + cover.shownValue)
              waitFor(savingDone, "setCoverArt locked", function () {
                expect(fakeCall(calls + 1).join(" ") === "foamy.lock setCoverArt off", "the call: " + fakeCall(calls + 1))
                expect(studio.notice.kind === "warning" && studio.notice.text === FoamyI18n.t("studio.result.locked.apply"), "locked: " + json(studio.notice))
                expect(cover.value === "custom" && cover.shownValue === "custom", "locked: the setting shows: " + cover.shownValue)
                writeFile(fake + "/cover-mode", "function-not-found\n")
                cover.select("off")
                waitFor(savingDone, "an older lock", function () {
                  expect(studio.notice.kind === "error" && studio.notice.text === FoamyI18n.t("studio.coverArt.older"), "older: " + json(studio.notice))
                  expect(cover.value === "custom" && cover.shownValue === "custom", "older: the setting shows: " + cover.shownValue)
                  writeFile(fake + "/cover-mode", "ok\n")
                  writeEntry({})
                  waitFor(function () {
                    return cover.value === "player"
                  }, "back to the player", function () {
                    // The look's own switch.
                    var art = find(studio.inspector, "studioArtwork")
                    expect(art.visible && art.enabled && art.checked, "the cover shows in the card")
                    art.toggled()
                    expectDraft('{"preset":"foamy","layout":{"media":{"artwork":false}}}')
                    expect(view.elementItem("media").artwork === false, "the canvas drops the cover")
                    art.toggled()
                    expectDraft('{"preset":"foamy"}')
                    find(studio.inspector, "studioStyles").picked("minimal")
                    expect(!art.enabled && find(studio.inspector, "studioArtworkNote").text === FoamyI18n.t("studio.artwork.noCover", FoamyI18n.t("studio.style.minimal")), "minimal has no cover")
                    find(studio.inspector, "studioStyles").picked("disc")
                    expect(art.enabled, "the disc has one")
                    capture("studio-media", next)
                  })
                })
              })
            })
          })
        })
      }
    },
    {
      name: "inspector: the password field's reveal",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("password")
        var reveal = find(studio.inspector, "studioReveal"), note = find(studio.inspector, "studioRevealNote")
        // Foamy's pill: its own default is "while typing" (its drawing
        // before round 4), and every style takes the choice.
        expect(reveal.visible && reveal.enabled && reveal.options.length === 2 && reveal.value === "typing", "the reveal choice: " + json(reveal.options) + " " + reveal.value)
        expect(reveal.options[1].label === FoamyI18n.t("studio.reveal.typing"), "labelled: " + reveal.options[1].label)
        expect(note.text === FoamyI18n.t("studio.reveal.hint"), "the note: " + note.text)
        var field = view.elementItem("password")
        expect(!field.surfaceShown, "the pill idle: only the hint")
        reveal.picked("always")
        expectDraft('{"preset":"foamy","layout":{"password":{"reveal":"always"}}}')
        expect(field.surfaceShown, "the pill shown while empty")
        reveal.picked("typing")
        expectDraft('{"preset":"foamy"}')
        find(studio.inspector, "studioStyles").picked("box")
        expect(reveal.enabled && reveal.value === "always", "the box: always, its own")
        reveal.picked("typing")
        expectDraft('{"preset":"foamy","layout":{"password":{"style":"box","reveal":"typing"}}}')
        expect(field.surfaceIdleHidden === true, "idle on the canvas: the surface hides")
        studio.previewState = "typing"
        expect(field.surfaceIdleHidden === false, "typing: it shows")
        studio.previewState = "idle"
        reveal.picked("always")
        expectDraft('{"preset":"foamy","layout":{"password":{"style":"box"}}}')
        reveal.picked("typing")
        // A new style keeps an explicit value, until it is that style's own.
        find(studio.inspector, "studioStyles").picked("card")
        expectDraft('{"preset":"foamy","layout":{"password":{"style":"card","reveal":"typing"}}}')
        find(studio.inspector, "studioStyles").picked("dots")
        expect(reveal.enabled && reveal.value === "typing", "the dots: while typing")
        expectDraft('{"preset":"foamy","layout":{"password":{"style":"dots"}}}')
        reveal.picked("always")
        expect(find(field, "dotsTrack").visible, "the dots' track while empty")
        expect(!find(studio.inspector, "studioItems").visible && !find(studio.inspector, "studioDetails").visible, "only the field's own keys")
        var undos = 0
        while (Draft.canUndo(studio.history)) {
          studio.undo()
          undos++
        }
        expect(undos === 9, "undo steps " + undos)
        next()
      }
    },
    {
      name: "inspector: the field's width, height, text, mask, hint and arrow",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("password")
        find(studio.inspector, "studioStyles").picked("box")
        var field = view.elementItem("password")
        var width = find(studio.inspector, "studioWidth"), height = find(studio.inspector, "studioHeight")
        var text = find(studio.inspector, "studioTextSize")
        expect(width && height && text && width.visible && width.value === 1 && width.from === 0.75 && width.to === 1.75, "the field's sliders")
        expect(text.valueText === FoamyI18n.t("studio.percent", 100), "shown in percent: " + text.valueText)
        var w1 = field.width
        width.committed(1.3)
        height.committed(1.2)
        text.committed(0.85)
        expectDraft('{"preset":"foamy","layout":{"password":{"style":"box","width":1.3,"height":1.2,"textSize":0.85}}}')
        expect(field.width > w1 * 1.25 && field.width <= view.width, "the canvas field's width " + w1 + " -> " + field.width)
        // A drag previews without a step; the release commits one.
        width.moved(1.5)
        expectDraft('{"preset":"foamy","layout":{"password":{"style":"box","width":1.3,"height":1.2,"textSize":0.85}}}')
        width.committed(1.3)
        var mask = find(studio.inspector, "studioMask"), hint = find(studio.inspector, "studioHintTone")
        expect(mask.value === "circle" && mask.options[0].label === "\u25cf" && mask.options[0].name === FoamyI18n.t("studio.mask.circle"), "the mask choice: " + json(mask.options))
        mask.picked("square")
        expect(hint.value === "normal", "the hint tone " + hint.value)
        hint.picked("muted")
        var shake = find(studio.inspector, "studioShake")
        expect(shake && shake.checked, "the session password shake starts enabled")
        shake.toggled()
        expect(studio.draft.layout.password.shake === false && !shake.checked, "the look saves disabled password feedback")
        studio.undo()
        expect(shake.checked && studio.draft.layout.password.shake === undefined, "undo restores the default feedback")
        var submit = find(studio.inspector, "studioSubmit")
        expect(submit.enabled && submit.checked, "the box's arrow")
        submit.toggled()
        expectDraft('{"preset":"foamy","layout":{"password":{"style":"box","width":1.3,"height":1.2,"textSize":0.85,"mask":"square","hint":"muted","submit":false}}}')
        expect(field.input.passwordCharacter === "\u25a0" && field.mutedHint && !find(field, "boxDivider").visible, "the canvas field follows")
        studio.inspector.reveal(submit)
        capture("studio-field", function () {
          studio.inspector.reveal(text)
          capture("studio-field-size", function () {
            // The dots and terminal have no arrow to leave out.
            find(studio.inspector, "studioStyles").picked("terminal")
            expect(!submit.enabled && find(studio.inspector, "studioSubmitNote").text === FoamyI18n.t("studio.submit.none", studio.styleLabel("terminal")), "the terminal's arrow note")
            submit.toggled()
            expect(studio.look.elements.password.submit === false, "a disabled switch changes nothing")
            var undos = 0
            while (Draft.canUndo(studio.history)) {
              studio.undo()
              undos++
            }
            // Committing the width it already had is no step.
            expect(undos === 8, "undo steps " + undos)
            next()
          })
        })
      }
    },
    {
      name: "inspector: alignment in the zone and the field's text",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("date")
        var align = find(studio.inspector, "studioAlign")
        expect(align && align.visible && align.value === "zone" && align.options.length === 4, "the alignment choice: " + (align ? json(align.options) : "missing"))
        expect(align.options[2].label === FoamyI18n.t("studio.align.center"), "its labels " + json(align.options))
        align.picked("start")
        expectDraft('{"preset":"foamy","layout":{"date":{"align":"start"}}}')
        var date = view.elementItem("date")
        // The column's start: its left edge, its right one right-to-left.
        var drawn = view.drawnRect("date"), columnStart = studio.rightToLeft ? (view.width + date.width) / 2 - drawn.width : (view.width - date.width) / 2
        expect(date.alignment === "start" && near(drawn.x, columnStart, 1), "the canvas date at the column's start " + json(drawn))
        expect(align.value === "start", "the choice follows " + align.value)
        // At 1.5 times the text (a theme's base size 18), the choice still
        // fits the pane with every label whole.
        Commons.Style.fontBaseSize = 18
        studio.inspector.reveal(align)
        expectFits(align, "the alignment choice at 1.5x")
        Commons.Style.fontBaseSize = 12
        studio.inspector.reveal(align)
        capture("studio-align", function () {
          align.picked("zone")
          expectDraft('{"preset":"foamy"}')
          studio.selectModule("password")
          var text = find(studio.inspector, "studioTextAlign")
          expect(text && text.visible && text.value === "auto" && text.options.length === 4, "the field's text choice")
          text.picked("end")
          expectDraft('{"preset":"foamy","layout":{"password":{"textAlign":"end"}}}')
          var field = view.elementItem("password"), hint = find(field, "unlockHint")
          // The end: the right inset, the left one right-to-left.
          var atEnd = studio.rightToLeft ? near(hint.x, field.fieldLeadingInset, 1) : near(hint.x + hint.width, field.width - field.fieldLeadingInset, 1)
          expect(field.textAlign === "end" && atEnd, "the canvas field's hint at the end " + [hint.x, hint.width, field.width])
          Commons.Style.fontBaseSize = 18
          studio.inspector.reveal(text)
          expectFits(text, "the field text choice at 1.5x")
          Commons.Style.fontBaseSize = 12
          studio.inspector.reveal(text)
          capture("studio-text-align", function () {
            text.picked("auto")
            expectDraft('{"preset":"foamy"}')
            var undos = 0
            while (Draft.canUndo(studio.history)) {
              studio.undo()
              undos++
            }
            expect(undos === 4, "undo steps " + undos)
            next()
          })
        })
      }
    },
    {
      name: "inspector: the status items",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("status")
        var list = find(studio.inspector, "studioItems")
        expect(list.visible && list === studio.inspector.checklist, "the checklist")
        var names = function () {
          return list.rows.map(function (r) {
            return r.name + (r.on ? "+" : "-")
          }).join()
        }
        // From the style's own contents (elementLimits' defaults).
        expect(names() === Layout.elementLimits().status.options.items.defaults.text.map(function (n) {
          return n + "+"
        }).concat(["volume-", "bluetooth-", "keyboard-", "uptime-", "load-", "memory-"]).join(), "rows " + names())
        var row = find(list, "studioItem-keyboard")
        expect(row && row.Accessible.role === Accessible.CheckBox && row.Accessible.name === FoamyI18n.t("studio.item.keyboard") && !row.Accessible.checked, "a named check box")
        list.toggle(4)
        expectDraft('{"preset":"foamy","layout":{"status":{"items":["network","battery","keyboard"]}}}')
        expect(find(view, "keyboardStatus").visible, "the layout shows on the canvas")
        // The keyboard: Up and Down walk, Alt moves, Space switches.
        list.forceActiveFocus(Qt.TabFocusReason)
        list.cursor = 2
        expect(list.keyPressed(Qt.Key_Up, Qt.AltModifier) && list.cursor === 1, "Alt+Up moves it")
        expectDraft('{"preset":"foamy","layout":{"status":{"items":["network","keyboard","battery"]}}}')
        list.keyPressed(Qt.Key_Up, Qt.AltModifier)
        list.keyPressed(Qt.Key_Up, Qt.AltModifier)
        expect(list.cursor === 0, "it stops at the top")
        expectDraft('{"preset":"foamy","layout":{"status":{"items":["keyboard","network","battery"]}}}')
        list.keyPressed(Qt.Key_End, Qt.NoModifier)
        expect(list.cursor === 7, "End")
        list.keyPressed(Qt.Key_Space, Qt.NoModifier)
        expect(Draft.same(studio.look.elements.status.items, ["keyboard", "network", "battery", "memory"]), "Space switches memory on")
        list.keyPressed(Qt.Key_Down, Qt.AltModifier)
        expect(Draft.same(studio.look.elements.status.items, ["keyboard", "network", "battery", "memory"]), "the last one shown can't go lower")
        // The grip: the canvas follows the drag, one step on release.
        var steps = studio.history.past.length
        expect(list.dragStart(3) && find(find(list, "studioItem-memory"), "studioItemGrip").visible, "dragging memory by its grip")
        list.dragMove(-2.4 * list.rowHeight)
        expect(list.dragTo === 1 && view.look.elements.status.items[1] === "memory" && studio.look.elements.status.items[3] === "memory", "the canvas shows it moved: " + json(view.look.elements.status.items))
        list.dragMove(-9 * list.rowHeight)
        expect(list.dragTo === 0, "held to the items shown: " + list.dragTo)
        list.dragEnd()
        expectDraft('{"preset":"foamy","layout":{"status":{"items":["memory","keyboard","network","battery"]}}}')
        expect(studio.history.past.length === steps + 1 && studio.previewDraft === null && list.cursor === 0, "one undo step")
        expect(!list.dragStart(6), "an item not shown has no place to drag")
        capture("studio-items", function () {
          // Never empty.
          for (var i = 0; i < 4; i++)
            list.toggle(0)
          expectDraft('{"preset":"foamy","layout":{"status":{"items":["battery"]}}}')
          expect(find(list, "studioItem-battery").last && !find(find(list, "studioItem-battery"), "studioItemGrip").visible, "the last item stays")
          studio.commit(Draft.clearItems(studio.draft))
          expectDraft('{"preset":"foamy"}')
          // A new style starts from its own contents.
          list.toggle(4)
          find(studio.inspector, "studioStyles").picked("pill")
          expectDraft('{"preset":"foamy","layout":{"status":{"style":"pill"}}}')
          find(studio.inspector, "studioStyles").picked("system")
          expect(names().indexOf("uptime+,memory+,load+,battery+,network-") === 0, "the panel's own rows: " + names())
          next()
        })
      }
    },
    {
      name: "inspector: the weather's details and place",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("weather")
        var details = find(studio.inspector, "studioDetails"), place = find(studio.inspector, "studioLocation")
        expect(details.visible && details.value === "temperature" && place.visible && !place.checked, "temperature only, no place")
        expect(find(studio.inspector, "studioLocationNote").text === FoamyI18n.t("studio.location.note") && find(studio.inspector, "studioWeatherSample").text === FoamyI18n.t("studio.weather.sample"), "the privacy notes")
        find(studio.inspector, "studioShown").toggled()
        details.picked("full")
        place.toggled()
        expectDraft('{"preset":"foamy","layout":{"weather":{"hidden":false,"details":"full","location":true}}}')
        expect(find(view, "weatherCondition").text.indexOf(FoamyI18n.t("studio.sample.condition")) !== -1 && find(view, "weatherLocation").text === FoamyI18n.t("studio.sample.place"), "the sample on the canvas")
        studio.inspector.flickable.contentY = studio.inspector.flickable.contentHeight
        capture("studio-weather", function () {
          place.toggled()
          details.picked("temperature")
          expectDraft('{"preset":"foamy","layout":{"weather":{"hidden":false}}}')
          next()
        })
      }
    },
    {
      name: "weather: available from the lock's catalog",
      wait: 0,
      run: function (next) {
        reset()
        waitFor(function () {
          return !studio.sources.catalogChecking && studio.sources.weatherTarget === true
        }, "the catalog", function () {
          expect(Number(readFile(fake + "/catalog-count").trim()) >= 1, "asked through the fake omarchy-shell")
          var row = find(studio.library, "studioLibrary-weather")
          expect(studio.weatherAvailable && row.enabled && row.detail === FoamyI18n.t("studio.hidden"), "the weather row: " + row.detail)
          // The lock says Foamy Weather isn't there.
          writeFile(fake + "/catalog", '{"version":3,"weather":{"target":false,"state":"unavailable"}}\n')
          studio.sources.checkCatalog()
          waitFor(function () {
            return !studio.sources.catalogChecking && studio.sources.weatherTarget === false
          }, "the catalog again", function () {
            expect(!studio.weatherAvailable && !row.enabled && row.detail === FoamyI18n.t("studio.needsWeather") && row.Accessible.description.indexOf(FoamyI18n.t("studio.needsWeather")) === 0, "disabled: " + row.detail)
            // Nothing shows it: a drag, Insert, the Shown switch; the keys skip it.
            studio.libraryDragStart("weather")
            expect(studio.libraryDrag === "" && studio.selected === "clock", "no drag from a disabled row")
            studio.selectModule("status")
            studio.library.keyPressed(Qt.Key_Down, Qt.NoModifier)
            expect(studio.selected === "status", "Down stays on the last usable row: " + studio.selected)
            studio.appKey(Qt.Key_BracketRight, Qt.NoModifier, "]")
            expect(studio.selected === "clock", "] skips the weather: " + studio.selected)
            studio.appKey(Qt.Key_BracketLeft, Qt.NoModifier, "[")
            expect(studio.selected === "status", "[ skips it too: " + studio.selected)
            studio.selectModule("weather")
            var shown = find(studio.inspector, "studioShown")
            expect(!shown.enabled && find(studio.inspector, "studioModuleNote").text === FoamyI18n.t("studio.needsWeather.hint"), "the inspector says why")
            shown.toggled()
            studio.library.keyPressed(Qt.Key_Insert, Qt.NoModifier)
            expectDraft('{"preset":"foamy"}')
            capture("studio-needs-weather", function () {
              // A weather already shown can still be selected and hidden.
              studio.commit({
                preset: "foamy",
                layout: {
                  weather: {
                    hidden: false
                  }
                }
              })
              expect(row.enabled && row.detail === FoamyI18n.t("studio.needsWeather") && shown.enabled, "a shown weather stays usable")
              shown.toggled()
              expectDraft('{"preset":"foamy"}')
              expect(!shown.enabled && !row.enabled, "and once hidden, can't come back")
              // Only a version 3 catalog that says yes or no counts.
              var sources = studio.sources
              sources.applyCatalog(0, '{"version":2,"elements":[]}')
              sources.applyCatalog(0, 'not json')
              sources.applyCatalog(1, '{"version":3,"weather":{"target":true}}')
              sources.applyCatalog(0, '{"version":3,"weather":{"target":"yes"}}')
              expect(sources.weatherTarget === false, "an older or failed answer keeps what is known")
              writeFile(fake + "/catalog", "fail\n")
              sources.checkCatalog()
              waitFor(function () {
                return !sources.catalogChecking
              }, "a lock that doesn't answer", function () {
                expect(sources.weatherTarget === false, "still known")
                writeFile(fake + "/catalog", '{"version":3,"weather":{"target":true,"state":"pending"}}\n')
                sources.checkCatalog()
                waitFor(function () {
                  return !sources.catalogChecking && sources.weatherTarget === true
                }, "the catalog back", function () {
                  expect(row.enabled, "usable again")
                  next()
                })
              })
            })
          })
        })
      }
    },
    {
      name: "library: drag a hidden module onto the canvas",
      wait: 0,
      run: function (next) {
        reset()
        studio.libraryDragStart("calendar")
        expect(studio.selected === "calendar" && studio.page === "module", "the dragged module is selected")
        // Over the library: nothing on the canvas yet.
        studio.libraryDragMove(scenePoint(studio.library, 40, 40), Qt.NoModifier)
        expect(canvas.gesture === null, "not over the canvas")
        // Over the canvas, 3 px off the top-start anchor: it snaps there.
        studio.libraryDragMove(viewToScene(400, 300), Qt.NoModifier)
        var g = canvas.gesture
        expect(g && g.insert && view.elementRects.calendar !== undefined, "the calendar follows the pointer: " + json(view.elementRects.calendar))
        var anchor = anchorOf(g, "top-start")
        studio.libraryDragMove(viewToScene(anchor.x + anchor.width / 2 + 3, anchor.y + anchor.height / 2 - 2), Qt.NoModifier)
        expect(canvas.gesture.result.zone === "top-start" && canvas.gesture.result.x.kind === "anchor", "snapped: " + json(canvas.gesture.result))
        expectDraft('{"preset":"foamy"}')
        capture("studio-library-drag", next)
      }
    },
    {
      name: "library: the drop shows it there",
      wait: 0,
      run: function (next) {
        studio.libraryDragEnd()
        // After the hidden weather, which waits in top-start.
        expectDraft('{"preset":"foamy","layout":{"calendar":{"zone":"top-start","order":1,"hidden":false}}}')
        expect(canvas.gesture === null && studio.libraryDrag === "", "the drag is over")
        // Dropped off the canvas: nothing changes.
        studio.libraryDragStart("calendar")
        studio.libraryDragMove(viewToScene(900, 500), Qt.NoModifier)
        studio.libraryDragMove(scenePoint(studio.library, 40, 40), Qt.NoModifier)
        expect(canvas.gesture === null, "left the canvas")
        studio.libraryDragEnd()
        expectDraft('{"preset":"foamy","layout":{"calendar":{"zone":"top-start","order":1,"hidden":false}}}')
        next()
      }
    },
    {
      name: "library: drag from the canvas onto the library hides",
      wait: 0,
      run: function (next) {
        expect(canvas.beginMove("media"), "beginMove media")
        canvas.moveGesture(-50 * inward * canvas.zoom, 0, Qt.NoModifier, scenePoint(studio.library, 60, 120))
        expect(canvas.hiding && studio.library.dropTarget, "over the library: drop to hide")
        canvas.finishGesture()
        expect(studio.look.elements.media.hidden === true, "media hidden: " + json(studio.draft))
        // The field never hides.
        canvas.beginMove("password")
        canvas.moveGesture(-50 * canvas.zoom, 0, Qt.NoModifier, scenePoint(studio.library, 60, 120))
        expect(!canvas.hiding, "the field isn't hidden by a drop")
        canvas.cancelGesture()
        // The keyboard: Insert shows, Delete hides, Up and Down walk.
        studio.selectModule("media")
        studio.library.forceActiveFocus()
        expect(studio.library.keyPressed(Qt.Key_Insert, Qt.NoModifier) && !studio.look.elements.media.hidden, "Insert shows")
        expect(studio.library.keyPressed(Qt.Key_Delete, Qt.NoModifier) && studio.look.elements.media.hidden, "Delete hides")
        studio.library.keyPressed(Qt.Key_Down, Qt.NoModifier)
        expect(studio.selected === "status", "Down selects the next module: " + studio.selected)
        studio.selectModule("password")
        studio.library.keyPressed(Qt.Key_Delete, Qt.NoModifier)
        expect(!studio.look.elements.password.hidden, "Delete never hides the field")
        canvas.forceActiveFocus()
        next()
      }
    },
    {
      name: "presets: the sidebar's first row opens the menu",
      wait: 0,
      run: function (next) {
        reset()
        expect(find(studio, "studioPresetStrip") === null, "no presets strip")
        var row = find(studio.library, "studioPresetButton")
        expect(row && row.visible && row.Accessible.role === Accessible.ButtonMenu, "the preset row")
        expect(row.text === FoamyI18n.t("studio.preset", FoamyI18n.t("studio.preset.foamy")) && row.detail === "", "row text: " + row.text + " / " + row.detail)
        // The first row of the library, above the modules.
        var rowTop = row.mapToItem(studio.library, 0, 0).y
        var clockTop = find(studio.library, "studioLibrary-clock").mapToItem(studio.library, 0, 0).y
        expect(rowTop === 0 && clockTop > rowTop + row.height, "the first row: " + rowTop + ", modules from " + clockTop)
        row.clicked()
        expect(studio.presetMenu.visible && studio.presetMenu.activeFocus, "the row opens the menu")
        var card = find(studio.presetMenu, "studioPresetMenu")
        var rowBottom = row.mapToItem(studio.presetMenu, 0, row.height).y
        expect(card.y >= rowBottom && card.y <= rowBottom + FoamyStyle.gap, "the menu drops from the row: " + card.y + " vs " + rowBottom)
        expect(studio.presetMenu.keyPressed(Qt.Key_Escape) && !studio.presetMenu.visible && row.activeFocus, "Esc closes it, back on the row")
        studio.commit({
          preset: "foamy",
          layout: {
            clock: {
              scale: 1.2
            }
          }
        })
        expect(row.detail === FoamyI18n.t("studio.edited"), "edited shows: " + row.detail)
        row.clicked()
        expect(studio.presetMenu.visible, "open again")
        row.clicked()
        expect(!studio.presetMenu.visible, "the row closes it too")
        next()
      }
    },
    {
      name: "presets: the menu",
      wait: 0,
      run: function (next) {
        reset()
        studio.presetMenu.open()
        expect(studio.presetMenu.visible && studio.presetMenu.cursor === 0, "open on the current preset")
        expect(find(studio.presetMenu, "studioPresetItem-fluent") !== null, "every preset is listed")
        studio.presetMenu.keyPressed(Qt.Key_Down)
        expect(studio.presetMenu.cursor === 4, "Down moves a row: " + studio.presetMenu.cursor)
        next()
      }
    },
    {
      name: "presets: the menu drawn",
      wait: 600,
      run: function (next) {
        capture("studio-preset-menu", next)
      }
    },
    {
      name: "presets: without changes a pick is immediate",
      wait: 0,
      run: function (next) {
        studio.presetMenu.keyPressed(Qt.Key_Return)
        expect(!studio.presetMenu.visible && studio.pendingPreset === "", "picked and closed")
        expectDraft('{"preset":"dock"}')
        studio.undo()
        expectDraft('{"preset":"foamy"}')
        next()
      }
    },
    {
      name: "presets: with changes it asks",
      wait: 0,
      run: function (next) {
        studio.commit({
          preset: "foamy",
          layout: {
            clock: {
              scale: 1.2
            }
          },
          background: {
            dim: 0.5
          }
        })
        studio.requestPreset("corner")
        expect(studio.pendingPreset === "corner" && find(studio, "studioPresetDialog").visible, "the question shows")
        expectDraft('{"preset":"foamy","layout":{"clock":{"scale":1.2}},"background":{"dim":0.5}}')
        capture("studio-preset-dialog", next)
      }
    },
    {
      name: "presets: replace, keep and cancel",
      wait: 0,
      run: function (next) {
        studio.answerPreset(false)
        expectDraft('{"preset":"corner"}')
        studio.undo()
        expectDraft('{"preset":"foamy","layout":{"clock":{"scale":1.2}},"background":{"dim":0.5}}')
        studio.requestPreset("corner")
        expect(find(studio, "studioPresetKeep").enabled, "the changes can be kept")
        studio.answerPreset(true)
        expectDraft('{"preset":"corner","layout":{"clock":{"scale":1.2}},"background":{"dim":0.5}}')
        studio.undo()
        studio.requestPreset("zen")
        expect(studio.appKey(Qt.Key_Escape, Qt.NoModifier, "") && studio.pendingPreset === "", "Esc cancels")
        expectDraft('{"preset":"foamy","layout":{"clock":{"scale":1.2}},"background":{"dim":0.5}}')
        // Esc on the question puts the keyboard back on the sidebar's preset row.
        studio.requestPreset("island")
        expect(studio.pendingPreset === "island", "it asks again")
        studio.cancelPreset()
        expect(studio.library.presetButton.activeFocus, "the preset row has the keyboard after the question")
        next()
      }
    },
    {
      name: "background: four sources, an animation",
      wait: 0,
      run: function (next) {
        reset()
        find(studio.library, "studioSceneBackground").clicked()
        var page = studio.scenePage
        expect(Draft.SOURCE_CHOICES.every(function (choice) {
          return find(page, "studioSource-" + choice) !== null
        }) && find(page, "studioSource-aurora") === null && find(page, "studioSource-black") === null, "the four sources")
        expect(find(page, "studioSource-omarchy").checked && backgroundSections() === "", "the wallpaper: no section of its own: " + backgroundSections())
        // The first animation, then any from the picker, each drawn by the
        // lock's own Backdrop in its still frame.
        find(page, "studioSource-animation").clicked()
        expectDraft('{"preset":"foamy","background":{"source":"aurora"}}')
        expect(find(page, "studioSource-animation").checked && backgroundSections() === "studioAnimationSection", "the animation section: " + backgroundSections())
        var animations = find(page, "studioAnimation")
        expect(JSON.stringify(animations.options) === JSON.stringify(Layout.DRAWN_SOURCES) && animations.value === "aurora", "every animation: " + json(animations.options))
        for (var a = 0; a < Layout.DRAWN_SOURCES.length; a++) {
          var tile = find(animations, "studioTile-" + Layout.DRAWN_SOURCES[a])
          var still = tile ? find(tile, "backdrop") : null
          expect(still && still.source === Layout.DRAWN_SOURCES[a] && !still.moving && still.phase === still.stillPhaseOf(still.source) && tile.Accessible.name === FoamyI18n.t("studio.source." + Layout.DRAWN_SOURCES[a]), "a still drawing of " + Layout.DRAWN_SOURCES[a])
          // The software renderer paints the still frame; no shader loads.
          var painted = still ? find(still, "backdropStill") : null
          var shader = still ? find(still, "backdropShader") : null
          expect(painted && painted.status === Loader.Ready && shader && !shader.active, "the still frame painted for " + Layout.DRAWN_SOURCES[a])
        }
        // An older look's "constellation" is Stars, chosen in the picker.
        studio.commit({
          preset: "foamy",
          background: {
            source: "constellation"
          }
        })
        expect(find(page, "studioSource-animation").checked && animations.value === "stars" && find(animations, "studioTile-constellation") === null, "the older constellation shows as Stars: " + animations.value)
        animations.picked("rain")
        expectDraft('{"preset":"foamy","background":{"source":"rain"}}')
        find(page, "studioSource-animation").clicked()
        expectDraft('{"preset":"foamy","background":{"source":"rain"}}')
        expect(find(page, "studioBlur").visible === false, "no blur for an animation")
        capture("studio-animation", next)
      }
    },
    {
      name: "background: a solid colour",
      wait: 0,
      run: function (next) {
        var page = studio.scenePage
        // The theme's background first, then a swatch or #rrggbb.
        find(page, "studioSource-color").clicked()
        expectDraft('{"preset":"foamy","background":{"source":"color"}}')
        expect(backgroundSections() === "studioColorSection", "the colour section: " + backgroundSections())
        expect(find(page, "studioSwatch-background").chosen && find(page, "studioSwatch-#000000") !== null && Layout.THEME_COLORS.every(function (name) {
          return find(page, "studioSwatch-" + name).Accessible.name === FoamyI18n.t("studio.color." + name)
        }), "the theme's swatches and black, named")
        find(page, "studioSwatch-#000000").choose()
        expectDraft('{"preset":"foamy","background":{"source":"color","color":"#000000"}}')
        var solid = find(view, "solidBackground")
        expect(solid && solid.visible && Qt.colorEqual(solid.color, "#000000"), "the canvas shows it")
        var hex = find(page, "studioColorHex")
        expect(hex.field.text === "#000000", "the field shows a hex colour: " + hex.field.text)
        hex.field.text = "C0FFEE"
        hex.dirty = true
        hex.commitEdit(false)
        expectDraft('{"preset":"foamy","background":{"source":"color","color":"#c0ffee"}}')
        expect(Qt.colorEqual(solid.color, "#c0ffee"), "typed: " + solid.color)
        waitFor(function () {
          return hex.field.text === "#c0ffee"
        }, "the field showing the colour as kept", function () {
          // Strict: anything but six hex digits is refused, and says how.
          hex.field.text = "#12g"
          hex.dirty = true
          expect(!hex.commitEdit(false) && hex.error === FoamyI18n.t("studio.color.invalid"), "refused: " + hex.error)
          expectDraft('{"preset":"foamy","background":{"source":"color","color":"#c0ffee"}}')
          expect(hex.field.maximumLength === 7, "at most 7 characters")
          hex.cancelEdit()
          find(page, "studioSwatch-accent").choose()
          expect(Qt.colorEqual(solid.color, Commons.Color.accent) && find(page, "studioSwatch-accent").chosen && hex.field.text === "", "a theme colour by name: " + solid.color)
          // Less help: none of the old explanations under the controls.
          var notes = []
          function walk(item) {
            if (!item)
              return
            if (item.visible && item.textFormat !== undefined && item.wrapMode === Text.Wrap && item.text !== "")
              notes.push(item.text)
            for (var i = 0; i < item.children.length; i++)
              walk(item.children[i])
          }
          walk(page)
          expect(notes.length === 0, "no notes on a colour background: " + json(notes))
          capture("studio-color", function () {
            find(page, "studioSource-omarchy").clicked()
            expect(backgroundSections() === "" && !solid.visible, "back to the wallpaper")
            expectDraft('{"preset":"foamy"}')
            next()
          })
        })
      }
    },
    {
      name: "background: Undo drops a colour typed but not entered",
      wait: 0,
      run: function (next) {
        reset()
        find(studio.library, "studioSceneBackground").clicked()
        var page = studio.scenePage
        find(page, "studioSource-color").clicked()
        var hex = find(page, "studioColorHex")
        hex.field.focusInput()
        var typed = [Qt.Key_F, Qt.Key_F, Qt.Key_0, Qt.Key_0, Qt.Key_0, Qt.Key_0]
        for (var t = 0; t < typed.length; t++)
          key(typed[t])
        expect(hex.field.text === "ff0000" && hex.editing, "typed: " + json(hex.field.text))
        expectDraft('{"preset":"foamy","background":{"source":"color"}}')
        // Undo hides the colour section, which ends the field's edit.
        find(studio, "studioUndo").clicked()
        expectDraft('{"preset":"foamy"}')
        expect(Draft.same(studio.history.present, studio.draft) && Draft.canRedo(studio.history) && !Draft.canUndo(studio.history), "the history is the draft's, Redo kept: " + json(studio.history.present))
        Qt.callLater(function () {
          find(studio, "studioRedo").clicked()
          expectDraft('{"preset":"foamy","background":{"source":"color"}}')
          expect(hex.visible && hex.field.text === "" && !hex.editing, "shown again without the dropped colour: " + json(hex.field.text))
          // The same colour typed again and entered is taken.
          hex.field.focusInput()
          for (var again = 0; again < typed.length; again++)
            key(typed[again])
          key(Qt.Key_Return)
          expectDraft('{"preset":"foamy","background":{"source":"color","color":"#ff0000"}}')
          next()
        })
      }
    },
    {
      name: "background: a colour typed but not entered is kept when a module is picked on the canvas",
      wait: 0,
      run: function (next) {
        reset()
        find(studio.library, "studioSceneBackground").clicked()
        var page = studio.scenePage
        find(page, "studioSource-color").clicked()
        var hex = find(page, "studioColorHex")
        hex.field.focusInput()
        var typed = [Qt.Key_F, Qt.Key_F, Qt.Key_0, Qt.Key_0, Qt.Key_0, Qt.Key_0]
        for (var t = 0; t < typed.length; t++)
          key(typed[t])
        expect(hex.field.text === "ff0000" && hex.editing, "typed: " + json(hex.field.text))
        // A press on a module picks it: the background page hides, which
        // ends the field's edit while the look still uses a colour.
        expect(canvas.beginMove("media"), "beginMove media")
        canvas.cancelGesture()
        Qt.callLater(function () {
          expectDraft('{"preset":"foamy","background":{"source":"color","color":"#ff0000"}}')
          next()
        })
      }
    },
    {
      name: "every text field's menu is in the app's language",
      wait: 0,
      run: function (next) {
        var expected = ["Undo", "Redo", "Cut", "Copy", "Paste", "Select all"].map(function (text) {
          return FoamyI18n.t(text)
        })
        // The number fields (offsets, a shape's sizes), the custom colour
        // and the preset name.
        var editors = findAll(studio, "safeEditor").concat(findAll(studio, "studioStepInput"))
        expect(editors.length >= 4, editors.length + " text fields")
        for (var i = 0; i < editors.length; i++) {
          var menu = editors[i].Controls.ContextMenu.menu, labels = []
          for (var m = 0; m < menu.count; m++)
            if (menu.itemAt(m).text)
              labels.push(menu.itemAt(m).text)
          expect(json(labels) === json(expected), "the menu of " + editors[i].Accessible.name + ": " + json(labels))
        }
        next()
      }
    },
    {
      name: "background page",
      wait: 0,
      run: function (next) {
        reset()
        find(studio.library, "studioSceneBackground").clicked()
        var page = studio.scenePage
        expect(studio.page === "background" && page.visible && !studio.inspector.visible, "the background page shows")
        find(page, "studioSource-animation").clicked()
        expectDraft('{"preset":"foamy","background":{"source":"aurora"}}')
        find(page, "studioSource-omarchy").clicked()
        find(page, "studioBlur").committed(0.5)
        expectDraft('{"preset":"foamy","background":{"blur":0.5}}')
        // The Omarchy wallpaper, as the lock finds it.
        expect(studio.sources.wallpaperPath !== "" && view.backgroundPath === studio.sources.wallpaperPath && !view.backgroundPrepared, "the wallpaper on the canvas: " + view.backgroundPath)
        // The file chooser's replies (it never runs here).
        studio.sources.applyPick(1, '{"ok":false,"code":"PORTAL_UNAVAILABLE","error":"no portal"}')
        expect(find(page, "studioPictureProblem").text === FoamyI18n.t("studio.pick.PORTAL_UNAVAILABLE"), "portal error: " + find(page, "studioPictureProblem").text)
        studio.sources.applyPick(127, "")
        expect(find(page, "studioPictureProblem").text === FoamyI18n.t("studio.helperUnavailable"), "no helper")
        // The picker runs under a generous timeout (the helper's own limit
        // is 30 minutes); a helper it had to stop is a failed chooser.
        var pickProcess = null
        for (var p = 0; p < studio.sources.data.length; p++)
          if (studio.sources.data[p].objectName === "studioPickProcess")
            pickProcess = studio.sources.data[p]
        expect(pickProcess && pickProcess.command[0] === "timeout" && pickProcess.command.indexOf("1830s") === 2 && pickProcess.command.indexOf("pick-picture") > 3, "pick-picture under timeout: " + (pickProcess ? JSON.stringify(pickProcess.command) : "missing"))
        studio.sources.applyPick(124, "")
        expect(find(page, "studioPictureProblem").text === FoamyI18n.t("studio.pick.PORTAL_FAILED"), "timed out: " + find(page, "studioPictureProblem").text)
        studio.sources.applyPick(0, '{"ok":true,"cancelled":true}')
        expect(studio.sources.pickError === "", "cancelled is no error")
        studio.sources.applyPick(0, '{"ok":true,"path":"/home/you/clip.gif"}')
        expect(studio.sources.pickError === "UNSUPPORTED", "a file the lock can't use: " + studio.sources.pickError)
        expectDraft('{"preset":"foamy","background":{"blur":0.5}}')
        // A picture: the theme colour until the helper has prepared it.
        studio.sources.applyPick(0, JSON.stringify({
          ok: true,
          path: test.picture
        }))
        expectDraft(JSON.stringify({
          preset: "foamy",
          background: {
            source: "picture",
            path: test.picture,
            blur: 0.5
          }
        }))
        expect(view.backgroundPath === "", "not decoded here, not yet prepared: " + view.backgroundPath)
        test.saved.waits = 0
        next()
      }
    },
    {
      name: "the picture is prepared by the helper",
      wait: 300,
      run: function (next) {
        var s = studio.sources
        if (s.pictureSource !== test.picture && !s.pictureError) {
          if (++test.saved.waits > 60)
            fail("the picture wasn't prepared: " + s.pictureError)
          runner.interval = 250
          runner.restart()
          return
        }
        expect(s.pictureError === "" && s.picturePath.indexOf(s.pictureDirectory) === 0, "prepared: " + s.picturePath + " " + s.pictureError)
        expect(view.backgroundPath === s.picturePath && view.backgroundPrepared, "the canvas shows the prepared picture")
        capture("studio-background", next)
      }
    },
    {
      name: "a file name that looks like markup is shown as text",
      wait: 0,
      run: function (next) {
        // As rich text, this name would make Qt decode the PNG in the
        // studio's process and lay it out 900 pixels tall.
        var png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
        var name = "/nonexistent/foamy-lock-studio/<img src='data:image/png;base64," + png + "' width='900' height='900'><b>x</b>.png"
        studio.sources.applyPick(0, JSON.stringify({
          ok: true,
          path: name
        }))
        var shown = find(studio.scenePage, "studioPicturePath")
        expect(shown && shown.text === name, "the name as it is: " + (shown ? shown.text : "missing"))
        expect(shown.textFormat === Text.PlainText && shown.implicitHeight < 60 && shown.lineCount === 1, "plain text, one line: " + shown.textFormat + " " + shown.implicitHeight)
        studio.notice = {
          kind: "warning",
          text: name
        }
        var status = find(studio, "studioStatus")
        expect(status.textFormat === Text.PlainText && status.text === name && status.implicitHeight < 120, "the status line too: " + status.implicitHeight)
        studio.notice = null
        // Every Text in the window and the lock view on its canvas.
        var rich = []
        var count = 0
        function walk(item) {
          if (!item)
            return
          // Qt Quick Controls' own placeholder inside the kit's text field
          // shows the field's placeholderText, which Studio never sets from
          // data (it has none today); the lint covers the plugin's own Text.
          if (item.textFormat !== undefined && item.elide !== undefined && String(item).indexOf("QQuickPlaceholderText") !== 0) {
            count++
            if (item.textFormat !== Text.PlainText) {
              var chain = []
              for (var up = item; up && chain.length < 6; up = up.parent)
                chain.push(String(up).replace(/\(0x[0-9a-f]+\)/, "") + (up.objectName ? "#" + up.objectName : ""))
              rich.push(chain.join(" < ") + ": " + String(item.text).slice(0, 40))
            }
          }
          var children = item.children || []
          for (var i = 0; i < children.length; i++)
            walk(children[i])
        }
        walk(studio.contentItem || studio)
        walk(view)
        expect(count > 50 && rich.length === 0, count + " Text items, not plain: " + JSON.stringify(rich))
        next()
      }
    },
    {
      name: "a missing picture is reported",
      wait: 0,
      run: function (next) {
        studio.sources.applyPick(0, '{"ok":true,"path":"/nonexistent/foamy-lock-studio/gone.png"}')
        test.saved.waits = 0
        next()
      }
    },
    {
      name: "the helper says it is missing",
      wait: 300,
      run: function (next) {
        var s = studio.sources
        if (s.pictureError !== "background-missing") {
          if (++test.saved.waits > 60)
            fail("no error for a missing picture: " + s.pictureError)
          runner.interval = 250
          runner.restart()
          return
        }
        expect(find(studio.scenePage, "studioPictureProblem").text === FoamyI18n.t("studio.picture.missing"), "missing picture")
        expect(view.backgroundPath === "", "the theme colour shows")
        next()
      }
    },
    {
      name: "a video wallpaper shows its still frame",
      wait: 0,
      run: function (next) {
        reset()
        var sources = studio.sources
        var video = test.out + "/missing-wallpaper.mp4";
        // The helper's sandboxed video-probe runs for real (never Omarchy's
        // poster.sh); a video it can't read leaves the theme colour.
        sources.applyWallpaper(0, JSON.stringify({
          ok: true,
          path: video,
          signature: "1:2:3"
        }))
        expect(sources.wallpaperIsVideo && sources.wallpaperPath === "" && view.backgroundPath === "", "until the frame is made, the theme colour")
        waitFor(function () {
          return !sources.posterBusy
        }, "video-probe", function () {
          expect(sources.wallpaperError === "video" && sources.wallpaperPath === "", "no frame: " + sources.wallpaperError)
          // A frame for another wallpaper is never shown.
          var poster = sources.videoDirectory + "ef".repeat(32) + ".png"
          var reply = JSON.stringify({
            ok: true,
            poster: poster,
            clip: null
          })
          sources.applyPoster(0, reply, "/elsewhere.mp4", "1:2:3")
          waitFor(function () {
            return !sources.posterBusy
          }, "video-probe again", function () {
            expect(sources.wallpaperPath === "", "a stale frame: " + sources.wallpaperPath)
            // Only a poster in the lock's video cache, from a reply that is ok.
            sources.applyPoster(0, JSON.stringify({
              ok: true,
              poster: test.picture
            }), video, "1:2:3")
            expect(sources.wallpaperPath === "" && sources.wallpaperError === "video", "a poster elsewhere: " + sources.wallpaperPath)
            sources.applyPoster(1, reply, video, "1:2:3")
            expect(sources.wallpaperPath === "", "a failed probe: " + sources.wallpaperPath)
            sources.applyPoster(0, reply, video, "1:2:3")
            expect(sources.wallpaperError === "" && sources.wallpaperPath === poster && view.backgroundPath === poster, "the still frame shows: " + sources.wallpaperPath)
            // Back to the picture wallpaper.
            sources.refreshWallpaper()
            waitFor(function () {
              return sources.wallpaperPath.indexOf("wallpaper.png") !== -1 && !sources.wallpaperIsVideo
            }, "the wallpaper back", next)
          })
        })
      }
    },
    // A video background: the fake helper answers video-probe and
    // video-convert (fake/foamy-lock-helper; no ffmpeg, no user's video).
    {
      name: "a video: the card from the probe",
      wait: 0,
      run: function (next) {
        reset()
        var sources = studio.sources
        sources.videoHelper = fake + "/foamy-lock-helper"
        writeFile(fake + "/video-mode", "ok\n")
        writeFile(fake + "/convert-mode", "ok\n")
        find(studio.library, "studioSceneBackground").clicked()
        var page = studio.scenePage
        expect(!find(page, "studioVideoCard").visible, "no card without a video")
        expect(find(page, "studioChoosePicture").text === FoamyI18n.t("studio.picture.chooseButton"), "the chooser offers videos")
        test.saved.video = "/home/you/Videos/waves.mp4"
        sources.applyPick(0, JSON.stringify({
          ok: true,
          path: test.saved.video
        }))
        expectDraft(JSON.stringify({
          preset: "foamy",
          background: {
            source: "picture",
            path: test.saved.video
          }
        }))
        expect(find(page, "studioVideoCard").visible, "the card shows for a video")
        expect(find(page, "studioPictureProblem").text === "", "a video is no picture problem")
        waitFor(function () {
          return sources.videoProbe !== null && sources.videoProbeKey === sources.clipKey
        }, "the probe", function () {
          var request = JSON.parse(readFile(fake + "/video-requests").trim().split("\n").pop().replace(/^video-probe /, ""))
          expect(request.path === test.saved.video && request.width === sources.videoSize[0] && request.height === sources.videoSize[1], "probed at the screen's native size: " + json(request))
          expect(page.cardState === "convertible", "convertible: " + page.cardState)
          var facts = [FoamyI18n.t("studio.video.minutes", [4, 12]), FoamyI18n.t("studio.video.size", [3840, 2160]), "HEVC", FoamyI18n.t("studio.video.megabytes", FoamyI18n.number(412, 0))].join(" · ")
          expect(find(page, "studioVideoFacts").text === facts && facts.indexOf("%") === -1, "facts: " + find(page, "studioVideoFacts").text)
          var size = sources.videoSize
          expect(find(page, "studioVideoPlan").text === FoamyI18n.t("studio.video.planCut", [60, size[0], size[1], FoamyI18n.number(30, 0)]), "what happens: " + find(page, "studioVideoPlan").text)
          expect(find(page, "studioVideoEstimate").text.indexOf(FoamyI18n.t("studio.video.estimate", FoamyI18n.t("studio.video.seconds", 15))) === 0, "the estimate: " + find(page, "studioVideoEstimate").text)
          var convert = find(page, "studioVideoConvert")
          expect(convert.visible && convert.enabled && !find(page, "studioVideoCancel").visible, "Convert, nothing running")
          expect(!find(page, "studioMotion").enabled && find(page, "studioMotionNote").text === FoamyI18n.t("studio.motion.needsClip"), "no Play before a clip")
          expect(!find(page, "studioPauseOnBattery").visible, "pause on battery only with Play")
          // The canvas shows the poster, unblurred so far (as the lock does).
          expect(view.backgroundPath === sources.videoProbe.poster && !view.backgroundPrepared && find(page, "studioVideoPoster").status !== Image.Error, "the poster on the canvas: " + view.backgroundPath)
          expect(sources.pictureError === "" && studio.scenePage.pictureStatus() === "", "no picture job for a video")
          capture("studio-video", next)
        })
      }
    },
    {
      name: "a video: converting, with progress and Cancel",
      wait: 0,
      run: function (next) {
        var sources = studio.sources
        var page = studio.scenePage
        writeFile(fake + "/convert-mode", "slow\n")
        find(page, "studioVideoConvert").clicked()
        expect(page.cardState === "converting" && find(page, "studioVideoCancel").visible && !find(page, "studioVideoConvert").visible, "converting: Cancel instead of Convert")
        waitFor(function () {
          return sources.convertProgress !== null && sources.convertProgress.frames === 450
        }, "progress", function () {
          var track = find(page, "studioVideoProgress")
          var fill = find(page, "studioVideoProgressFill")
          expect(track.visible && near(fill.width, track.width / 4), "a quarter done: " + fill.width + " of " + track.width)
          expect(find(page, "studioVideoProgressText").text === FoamyI18n.t("studio.video.converting", [FoamyI18n.number(450, 0), FoamyI18n.number(1800, 0)]), "frames done: " + find(page, "studioVideoProgressText").text)
          // A second request while one runs is turned away by the app.
          expect(!sources.convertVideo(), "one conversion at a time")
          capture("studio-video-converting", function () {
            find(page, "studioVideoCancel").clicked()
            waitFor(function () {
              return !sources.converting
            }, "the cancel", function () {
              expect(sources.convertError === "cancelled" && find(page, "studioVideoProblem").text === FoamyI18n.t("studio.video.cancelled"), "cancelled: " + sources.convertError)
              expect(page.cardState === "convertible" && sources.clip === "", "nothing kept")
              next()
            })
          })
        })
      }
    },
    {
      name: "a video: converted, then Play and Pause on battery",
      wait: 0,
      run: function (next) {
        var sources = studio.sources
        var page = studio.scenePage
        writeFile(fake + "/convert-mode", "ok\n")
        find(page, "studioVideoConvert").clicked()
        waitFor(function () {
          return page.cardState === "ready"
        }, "the clip", function () {
          var mb = FoamyI18n.t("studio.video.megabytes", FoamyI18n.number(72, 0))
          expect(find(page, "studioVideoReady").text === FoamyI18n.t("studio.video.ready", mb), "ready: " + find(page, "studioVideoReady").text)
          expect(sources.clip.indexOf(sources.videoDirectory) === 0, "the clip in the lock's cache: " + sources.clip)
          var motion = find(page, "studioMotion")
          expect(motion.enabled && find(page, "studioMotionNote").text === FoamyI18n.t("studio.motion.hint"), "Play can be chosen now")
          motion.picked("play")
          expectDraft(JSON.stringify({
            preset: "foamy",
            background: {
              source: "picture",
              path: test.saved.video,
              motion: "play"
            }
          }))
          var battery = find(page, "studioPauseOnBattery")
          expect(battery.visible && battery.checked, "pause on battery, on by default")
          battery.toggled()
          expectDraft(JSON.stringify({
            preset: "foamy",
            background: {
              source: "picture",
              path: test.saved.video,
              motion: "play",
              pauseOnBattery: false
            }
          }))
          battery.toggled()
          expectDraft(JSON.stringify({
            preset: "foamy",
            background: {
              source: "picture",
              path: test.saved.video,
              motion: "play"
            }
          }))
          // The probe after the conversion found the clip too.
          waitFor(function () {
            return sources.videoProbe !== null && sources.videoProbe.clip === sources.clip
          }, "the probe finds the clip", function () {
            capture("studio-video-ready", function () {
              motion.picked("still")
              expectDraft(JSON.stringify({
                preset: "foamy",
                background: {
                  source: "picture",
                  path: test.saved.video
                }
              }))
              next()
            })
          })
        })
      }
    },
    {
      name: "a video: limits and errors disable Convert with the reason",
      wait: 0,
      run: function (next) {
        var sources = studio.sources
        var page = studio.scenePage
        var probeOf = function (mode, path, then) {
          writeFile(fake + "/video-mode", mode + "\n")
          sources.applyPick(0, JSON.stringify({
            ok: true,
            path: path
          }))
          waitFor(function () {
            return sources.videoProbe !== null && sources.videoProbeKey === sources.clipKey
          }, mode, then)
        }
        probeOf("codec", "/home/you/Videos/studio.mov", function () {
          var convert = find(page, "studioVideoConvert")
          expect(page.cardState === "limit" && convert.visible && !convert.enabled, "Convert disabled for a limit")
          expect(find(page, "studioVideoProblem").text === FoamyI18n.t("studio.video.limit.unsupported-codec", "PRORES"), "the codec: " + find(page, "studioVideoProblem").text)
          expect(find(page, "studioVideoPlan").text === "" && !find(page, "studioVideoEstimate").visible, "no plan or estimate over a limit")
          probeOf("large", "/home/you/Videos/huge.mkv", function () {
            expect(find(page, "studioVideoProblem").text === FoamyI18n.t("studio.video.limit.input-too-large"), "too large")
            expect(find(page, "studioVideoFacts").text === FoamyI18n.t("studio.video.megabytes", FoamyI18n.number(3000, 0)), "only the size: " + find(page, "studioVideoFacts").text)
            expect(!find(page, "studioVideoConvert").enabled, "Convert disabled")
            probeOf("broken", "/home/you/Videos/broken.webm", function () {
              expect(page.cardState === "problem" && find(page, "studioVideoProblem").text === FoamyI18n.t("studio.video.problem.decode-failed"), "a broken video: " + find(page, "studioVideoProblem").text)
              expect(!find(page, "studioVideoConvert").enabled && view.backgroundPath === "", "nothing to convert, the theme colour")
              probeOf("ok", "/home/you/Videos/again.mp4", function () {
                writeFile(fake + "/convert-mode", "fail\n")
                find(page, "studioVideoConvert").clicked()
                waitFor(function () {
                  return !sources.converting
                }, "the failed conversion", function () {
                  expect(find(page, "studioVideoProblem").text === FoamyI18n.t("studio.video.failed.output-too-large"), "a failed conversion: " + find(page, "studioVideoProblem").text)
                  expect(page.cardState === "convertible", "Convert again")
                  next()
                })
              })
            })
          })
        })
      }
    },
    {
      name: "a video Omarchy wallpaper gets the same card",
      wait: 0,
      run: function (next) {
        reset()
        var sources = studio.sources
        writeFile(fake + "/video-mode", "ok\n")
        find(studio.library, "studioSceneBackground").clicked()
        var page = studio.scenePage
        find(page, "studioSource-omarchy").clicked()
        var video = test.out + "/wallpaper-loop.webm";
        sources.applyWallpaper(0, JSON.stringify({
          ok: true,
          path: video,
          signature: "4:5:6"
        }))
        expect(sources.clipSource === video && find(page, "studioVideoCard").visible, "the card for the wallpaper")
        waitFor(function () {
          return sources.videoProbe !== null && sources.videoProbeKey === sources.clipKey && !sources.posterBusy
        }, "its probe", function () {
          expect(page.cardState === "convertible" && find(page, "studioVideoConvert").enabled, "it can be converted")
          // Its still is the same probe's poster (the stand-in helper's, never poster.sh).
          expect(sources.wallpaperError === "" && sources.wallpaperPath === sources.videoProbe.poster && sources.wallpaperPath !== "", "the wallpaper's still from video-probe: " + sources.wallpaperPath)
          var probes = readFile(fake + "/video-requests").trim().split("\n").filter(function (line) {
            return line.indexOf(video) !== -1
          })
          expect(probes.length >= 2 && probes.every(function (line) {
            return line.indexOf("video-probe ") === 0
          }), "probed: " + json(probes))
          sources.refreshWallpaper()
          waitFor(function () {
            return sources.wallpaperPath.indexOf("wallpaper.png") !== -1 && !sources.wallpaperIsVideo
          }, "the wallpaper back", function () {
            expect(!find(page, "studioVideoCard").visible, "no card for a picture wallpaper")
            sources.videoHelper = ""
            next()
          })
        })
      }
    },
    {
      name: "shapes: the page, add, edit, move, remove",
      wait: 0,
      run: function (next) {
        reset()
        find(studio.library, "studioSceneShapes").clicked()
        var page = studio.scenePage
        expect(studio.page === "shapes" && page.visible && find(page, "studioSceneShapesSection").visible, "the shapes page shows")
        expect(find(page, "studioShapesEmpty").visible && !find(page, "studioShapeInspector").visible, "no shapes, nothing selected")
        expect(find(studio.library, "studioSceneShapes").detail === FoamyI18n.t("studio.shapes.none"), "the library says none")
        var add = find(page, "studioAddShape")
        expect(json(add.options) === json(Draft.SHAPE_CHOICES), "the templates and a box around the module: " + json(add.options))
        for (var c = 0; c < Draft.SHAPE_CHOICES.length; c++)
          expect(find(add, "studioTile-" + Draft.SHAPE_CHOICES[c]) !== null, "a drawing of " + Draft.SHAPE_CHOICES[c])
        add.picked("island")
        expectDraft(json({
          preset: "foamy",
          background: {
            shapes: Layout.template("island")
          }
        }))
        expect(studio.selectedShape === 0 && find(page, "studioShapeInspector").visible, "the new shape is selected")
        expect(find(page, "studioShape-0").text === FoamyI18n.t("studio.shape.around", [FoamyI18n.t("studio.shape.kind.box"), [studio.moduleLabel("clock"), studio.moduleLabel("date")].join(", ")]), "its summary: " + find(page, "studioShape-0").text)
        expect(find(studio.library, "studioSceneShapes").detail === FoamyI18n.tn("studio.shapes.count", 1), "the library counts it")
        // The canvas draws it with the lock's own code and outlines it.
        expect(view.shapeGeometry.length === 1 && find(canvas, "studioShapeSelection").visible, "drawn and outlined")
        // Edits: padding, corners, fill; each one step, and back is nothing.
        var steps = studio.history.past.length
        find(page, "studioShapePadX").committed(40)
        expect(Draft.shapesOf(studio.look)[0].pad.x === 40 && studio.history.past.length === steps + 1, "padding: one step")
        find(page, "studioShapePadX").committed(34)
        expectDraft(json({
          preset: "foamy",
          background: {
            shapes: Layout.template("island")
          }
        }))
        find(page, "studioShapeRadiusAuto").toggled()
        expect(Draft.shapesOf(studio.look)[0].radius === "auto" && !find(page, "studioShapeRadius").enabled, "match the module's corners")
        find(page, "studioShapeRadiusAuto").toggled()
        find(page, "studioShapeRadius").committed(40)
        find(page, "studioShapeOpacity").moved(0.5)
        expect(view.shapeGeometry[0].opacity === 0.5 && Draft.shapesOf(studio.look)[0].fill.opacity === 0.82, "a drag shows on the canvas only")
        find(page, "studioShapeOpacity").committed(0.83)
        expect(Draft.shapesOf(studio.look)[0].fill.opacity === 0.83, "1 % steps: " + json(Draft.shapesOf(studio.look)[0].fill))
        find(page, "studioShapeOpacity").committed(0.82)
        find(page, "studioShapeFill").picked("glass")
        expect(view.shapeGeometry[0].fill === "glass", "the fill on the canvas")
        find(page, "studioShapeFill").picked("auto")
        expectDraft(json({
          preset: "foamy",
          background: {
            shapes: Layout.template("island")
          }
        }))
        // What it wraps: modules, then one more.
        find(page, "studioShapeWrap").picked("modules")
        expect(json(Draft.shapesOf(studio.look)[0].wrap) === json({
          modules: ["date", "clock"]
        }), "modules: " + json(Draft.shapesOf(studio.look)[0].wrap))
        find(page, "studioShapeModule-media").toggled()
        expect(json(Draft.shapesOf(studio.look)[0].wrap) === json({
          modules: ["date", "clock", "media"]
        }), "one more module")
        find(page, "studioShapeWrap").picked("zones")
        var zones = find(page, "studioShapeZones")
        expect(zones.visible && zones.multiple && zones.zones.length === 2, "the zone picker picks several: " + json(zones.zones))
        zones.picked("bottom-start")
        expect(json(Draft.shapesOf(studio.look)[0].wrap.zones) === json(["top-center"]), "a zone off: " + json(Draft.shapesOf(studio.look)[0].wrap))
        // A second shape: order, then remove; Delete on the canvas and Esc.
        add.picked("frame")
        expect(studio.selectedShape === 1 && find(page, "studioShape-1").text === FoamyI18n.t("studio.shape.frameText", FoamyI18n.t("studio.shape.style.auto")), "the frame, selected: " + find(page, "studioShape-1").text)
        expect(find(page, "studioShapeStyle").visible && !find(page, "studioShapeFill").visible, "a frame's keys only")
        find(page, "studioShapeUp-1").clicked()
        expect(Draft.shapesOf(studio.look)[0].kind === "frame" && studio.selectedShape === 0, "moved up")
        find(page, "studioShapeDown-0").clicked()
        expect(Draft.shapesOf(studio.look)[1].kind === "frame" && studio.selectedShape === 1, "moved down")
        canvas.forceActiveFocus()
        canvas.keyPressed(Qt.Key_Delete, 0)
        expect(Draft.shapesOf(studio.look).length === 1, "Delete removes the selected shape")
        studio.selectShape(0)
        studio.appKey(Qt.Key_Escape, 0, "")
        expect(studio.selectedShape === -1 && studio.page === "shapes", "Esc: no shape selected")
        // A click on the shape where no module is selects it.
        var s0 = view.shapeGeometry[0]
        canvas.tapAt(s0.x + 3, s0.y + s0.height / 2)
        expect(studio.selectedShape === 0, "a click on the shape selects it")
        find(page, "studioShapeRemove-0").clicked()
        expectDraft('{"preset":"foamy"}')
        studio.undo()
        expect(Draft.shapesOf(studio.look).length === 1, "undo brings it back")
        // Four at most: the tiles are disabled, with the reason.
        for (var n = 0; n < 3; n++)
          studio.commit(Draft.addShape(studio.draft, "frame"))
        expect(!add.enabled && find(page, "studioAddShapeNote").text === FoamyI18n.t("studio.shape.full"), "four shapes")
        studio.commit(Draft.removeShape(studio.draft, 3))
        add.picked("cinema")
        expect(Draft.shapesOf(studio.look).length === 3 && find(page, "studioAddShapeNote").text !== "", "no room for two bars: " + find(page, "studioAddShapeNote").text)
        studio.history = Draft.history({
          preset: "foamy"
        })
        studio.commit(Draft.addShape({
          preset: "foamy"
        }, "sheet"))
        studio.selectShape(0)
        expect(find(page, "studioShapeEdge").visible && find(page, "studioShapeSize-min").visible && find(page, "studioShapeInner").visible, "a panel's keys")
        const size = find(page, "studioShapeSize-min")
        const spin = find(size, "studioStepInput")
        expect(spin.from === 0 && spin.to === 4000 && spin.stepSize === 1, "pixel range and increment")
        spin.forceActiveFocus()
        for (const digit of [Qt.Key_4, Qt.Key_0, Qt.Key_0, Qt.Key_0])
          key(digit)
        key(Qt.Key_Return)
        expect(size.value === 4000 && Draft.shapesOf(studio.look)[0].size.min.px === 4000, "four-digit upper limit commits")
        studio.undo()
        canvas.forceActiveFocus()
        capture("studio-shapes", function () {
          // The panel's keys, scrolled into view.
          var flick = null
          for (var f = 0; f < page.children.length; f++)
            if (page.children[f].contentY !== undefined)
              flick = page.children[f]
          flick.contentY = Math.max(0, flick.contentHeight - flick.height)
          capture("studio-shapes-panel", function () {
            flick.contentY = 0
            next()
          })
        })
      }
    },
    {
      name: "shapes: Undo drops a border width typed but not entered",
      wait: 0,
      run: function (next) {
        reset()
        var island = Layout.template("island")[0]
        island.border = {
          width: 0
        }
        studio.commit({
          preset: "foamy",
          background: {
            shapes: [island]
          }
        })
        studio.selectShape(0)
        var page = studio.scenePage
        find(page, "studioShapeBorder").picked("accent")
        var picked = studio.draft
        var width = find(page, "studioShapeBorderWidth")
        var editor = find(width, "studioStepInput")
        expect(width.visible && editor.text === width.format(1), "the border's width shows: " + json(editor.text))
        editor.forceActiveFocus()
        key(Qt.Key_3)
        expect(editor.text === "3" && editor.activeFocus, "typed: " + json(editor.text))
        expectDraft(json(picked))
        // The toolbar's Undo leaves the keys where they are. It takes the
        // border away, which hides the width field and ends its edit.
        find(studio, "studioUndo").clicked()
        expect(!width.visible && Draft.shapesOf(studio.look)[0].border.width === 0, "no border, no width field")
        expect(Draft.same(studio.history.present, studio.draft) && Draft.canRedo(studio.history), "the history is the draft's, Redo kept: " + json(studio.history.present))
        Qt.callLater(function () {
          find(studio, "studioRedo").clicked()
          expectDraft(json(picked))
          expect(width.visible && editor.text === width.format(1), "shown again without the dropped width: " + json(editor.text))
          next()
        })
      }
    },
    {
      name: "shapes: a border width typed but not entered is dropped when Move up or its Undo brings a shape without a border",
      wait: 0,
      run: function (next) {
        reset()
        // A box without a border, then a panel with one; the panel selected.
        var island = Layout.template("island")[0]
        island.border = {
          width: 0
        }
        studio.commit({
          preset: "foamy",
          background: {
            shapes: [island].concat(Layout.template("split"))
          }
        })
        var page = studio.scenePage
        studio.selectShape(1)
        var width = find(page, "studioShapeBorderWidth")
        var editor = find(width, "studioStepInput")
        expect(width.visible && editor.text === width.format(3), "the panel's border width shows: " + json(editor.text))
        var typeFive = function () {
          editor.forceActiveFocus()
          key(Qt.Key_5)
          expect(editor.text === "5" && editor.activeFocus, "typed: " + json(editor.text))
        }
        // Move up (a kit button: the keys stay in the field) brings the box
        // to the selected place before the selection follows the panel: the
        // width field hides while the move is being applied.
        typeFive()
        var before = studio.draft
        find(page, "studioShapeUp-1").clicked()
        var shapes = Draft.shapesOf(studio.look)
        expect(Draft.same(studio.history.present, studio.draft) && Draft.same(Draft.undo(studio.history).present, before), "Move up: one step, the history is the draft's: " + json(studio.history.present))
        expect(studio.selectedShape === 0 && shapes[0].border.width === 3 && shapes[1].border.width === 0 && editor.text === width.format(3), "the panel moved up, both borders as they were: " + json(shapes))
        Qt.callLater(function () {
          // Undo of the move brings the box back to the selected place.
          var moved = studio.draft
          typeFive()
          find(studio, "studioUndo").clicked()
          expect(!width.visible && Draft.same(studio.draft, before), "Undo: the box selected, the order as it was")
          expect(Draft.same(studio.history.present, studio.draft) && Draft.canRedo(studio.history), "the history is the draft's, Redo kept: " + json(studio.history.present))
          Qt.callLater(function () {
            find(studio, "studioRedo").clicked()
            expectDraft(json(moved))
            next()
          })
        })
      }
    },
    {
      name: "shapes: Wrap in a shape on the media card",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("media")
        var wrap = find(studio.inspector, "studioWrapShape")
        expect(wrap.visible && wrap.text === FoamyI18n.t("studio.shape.wrapIn"), "the inspector offers it: " + wrap.text)
        wrap.clicked()
        expectDraft(json({
          preset: "foamy",
          background: {
            shapes: [Draft.aroundShape("media")]
          }
        }))
        expect(studio.page === "shapes" && studio.selectedShape === 0, "its shape, selected")
        var media = find(view, "mediaRow")
        var r = view.drawnRect("media"), s = view.shapeGeometry[0]
        expect(media.color.a === 0 && near(s.x, r.x, 1e-6) && near(s.width, r.width, 1e-6) && near(s.radius, media.radius, 1e-6), "exactly the card's own surface: " + json(s) + " for " + json(r))
        // It follows the card wherever it goes.
        studio.commit(Draft.setOffset(studio.draft, "media", {
          x: 0.05,
          y: -0.04
        }))
        r = view.drawnRect("media")
        s = view.shapeGeometry[0]
        expect(near(s.x, r.x, 1e-6) && near(s.y, r.y, 1e-6), "it follows an offset: " + json(s) + " for " + json(r))
        studio.selectModule("media")
        expect(find(studio.inspector, "studioWrapShape").text === FoamyI18n.t("studio.shape.editOwn"), "then: Edit its shape")
        find(studio.inspector, "studioWrapShape").clicked()
        expect(studio.page === "shapes" && studio.selectedShape === 0 && Draft.shapesOf(studio.look).length === 1, "the same shape again")
        capture("studio-wrap", next)
      }
    },
    {
      name: "shapes: advice in the checker, never a block",
      wait: 0,
      run: function (next) {
        reset()
        studio.commit({
          preset: "foamy",
          background: {
            shapes: [
              {
                kind: "box",
                wrap: {
                  modules: ["weather"]
                }
              }
            ]
          }
        })
        waitFor(function () {
          return !studio.checker.pending
        }, "the checker", function () {
          var advice = studio.checker.problems.filter(function (p) {
            return p.advice
          })
          expect(advice.length >= 1 && advice[0].code === "shape-empty" && advice[0].shape === 0, "advice: " + json(studio.checker.problems))
          expect(!studio.applyBlocked && json(canvas.problemNames) === "[]", "advice never blocks Apply nor outlines a problem")
          expect(studio.problemText(advice[0]) === FoamyI18n.t("studio.problem.shape-empty", [1, advice[0].label]), "in words: " + studio.problemText(advice[0]))
          next()
        })
      }
    },
    // The acceptance test: every built-in preset made from plain foamy with
    // the real controls (a generated recipe; tests/studio-recipe.js), equal
    // to the preset's look, and drawn as a view of the preset draws it.
    {
      name: "acceptance: every preset from Lock Studio's controls",
      wait: 0,
      run: function (next) {
        test.saved.acceptAt = 0
        test.saved.acceptSteps = 0
        next()
      }
    },
    {
      name: "acceptance: one preset",
      wait: 0,
      run: function (next) {
        var name = Layout.SELECTABLE_PRESETS[test.saved.acceptAt]
        var target = Layout.preset(name)
        var recipe = Recipe.recipeFor(target)
        expect(recipe.problems.length === 0, name + ": " + json(recipe.problems))
        reset()
        for (var i = 0; i < recipe.steps.length; i++)
          recipeStep(recipe.steps[i])
        expect(Recipe.sameLook(studio.look, target), name + ": made " + json(Recipe.comparable(studio.look)) + ", the preset is " + json(Recipe.comparable(target)))
        expect(Draft.same(studio.look.background, target.background) && Draft.same(studio.look.glass, target.glass), name + ": the background and glass")
        test.saved.acceptSteps += recipe.steps.length
        var reference = Qt.createQmlObject('import QtQuick; SampleView { opacity: 0; z: -1 }', studio, Qt.resolvedUrl("AcceptView.qml"))
        reference.width = view.width
        reference.height = view.height
        reference.rightToLeft = view.rightToLeft
        reference.timeFormat = view.timeFormat
        reference.showUserInfo = view.showUserInfo
        reference.showMedia = view.showMedia
        reference.previewState = view.previewState
        reference.look = target
        // Once the reference view has laid out (its fonts and images).
        function drawnAlike() {
          return json(find(view, "decoration").surfaces) === json(find(reference, "decoration").surfaces) && json(view.elementRects) === json(reference.elementRects)
        }
        test.saved.acceptWhat = function () {
          return name + ": the canvas draws " + json(find(view, "decoration").surfaces) + " " + json(view.elementRects) + ", the preset " + json(find(reference, "decoration").surfaces) + " " + json(reference.elementRects)
        }
        waitFor(drawnAlike, test.saved.acceptWhat, function () {
          reference.destroy()
          ok(name + " recreated in " + recipe.steps.length + " steps")
          if (++test.saved.acceptAt < Layout.SELECTABLE_PRESETS.length)
            test.at--
          else
            ok("acceptance: " + Layout.SELECTABLE_PRESETS.length + " presets, " + test.saved.acceptSteps + " control steps")
          next()
        }, 4000)
      }
    },
    {
      name: "Move up and Move down in zone",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("clock")
        var up = find(studio.inspector, "studioMoveUp"), down = find(studio.inspector, "studioMoveDown")
        expect(up.enabled && !down.enabled, "the clock is under the date")
        up.clicked()
        expectDraft('{"preset":"foamy","layout":{"clock":{"order":0},"date":{"order":1}}}')
        expect(!find(studio.inspector, "studioMoveUp").enabled && find(studio.inspector, "studioMoveDown").enabled, "now on top")
        find(studio.inspector, "studioMoveDown").clicked()
        expectDraft('{"preset":"foamy"}')
        studio.selectModule("media")
        expect(!find(studio.inspector, "studioMoveUp").enabled && !find(studio.inspector, "studioMoveDown").enabled, "alone in its zone")
        next()
      }
    },
    {
      name: "glass and dim page",
      wait: 0,
      run: function (next) {
        reset()
        find(studio.library, "studioSceneGlass").clicked()
        var page = studio.scenePage
        expect(studio.page === "glass" && find(page, "studioDim").visible, "the glass and dim page shows")
        find(page, "studioDim").stepBy(1)
        find(page, "studioGlassOpacity").committed(0.4)
        find(page, "studioTint").picked("accent")
        // 1 % steps: the presets use dims like 0.12.
        expectDraft('{"preset":"foamy","background":{"dim":0.26},"glass":{"opacity":0.4,"tint":"accent"}}')
        find(page, "studioDim").committed(0.12)
        expect(studio.look.background.dim === 0.12, "dim takes 12 %: " + studio.look.background.dim)
        find(page, "studioDim").committed(0.95)
        expect(studio.look.background.dim === 0.9, "dim keeps to 90 %: " + studio.look.background.dim)
        studio.selectModule("media")
        studio.page = "glass"
        capture("studio-glass", next)
      }
    },
    {
      name: "accessibility: the tab order",
      wait: 0,
      run: function (next) {
        reset()
        canvas.forceActiveFocus()
        // Tab from the canvas all the way round: every stop has a name and a
        // role, and the order reaches every pane.
        var item = canvas, stops = []
        for (var i = 0; i < 300; i++) {
          item = item.nextItemInFocusChain(true)
          if (!item || item === canvas)
            break
          stops.push(item)
        }
        expect(item === canvas, "Tab comes back to the canvas after " + stops.length + " stops")
        var names = []
        for (var s = 0; s < stops.length; s++) {
          var stop = stops[s]
          var name = String(stop.Accessible.name || "")
          expect(name !== "" && stop.Accessible.role !== Accessible.NoRole, "a stop without a name or role: " + stop + " " + stop.objectName + " (name " + JSON.stringify(name) + ", role " + stop.Accessible.role + ")")
          expect(stop.visible && stop.enabled, "a hidden or disabled stop: " + stop)
          names.push(stop.objectName || name)
        }
        var wanted = ["studioPresetButton", "studioPreview", "studioHelp", "studioLibrary-clock", "studioSceneBackground", "studioZonesSwitch", "studioSnapSwitch", "studioStates", "studioTipPrevious", "studioTipNext"]
        for (var w = 0; w < wanted.length; w++)
          expect(names.indexOf(wanted[w]) !== -1, "Tab reaches " + wanted[w] + ": " + json(names))
        expect(stops.indexOf(find(studio, "studioMonitor").triggerItem) !== -1, "Tab reaches the screen dropdown")
        // Disabled buttons are skipped (nothing to apply, undo or reset).
        expect(names.indexOf("studioApply") === -1 && names.indexOf("studioUndo") === -1 && names.indexOf("studioReset") === -1, "disabled buttons are skipped")
        ok(stops.length + " tab stops, all named")
        next()
      }
    },
    {
      name: "header: icon buttons with names and tooltips",
      wait: 0,
      run: function (next) {
        reset()
        var buttons = [
          {
            id: "studioUndo",
            name: "studio.undo",
            keys: "studio.key.undo.keys"
          },
          {
            id: "studioRedo",
            name: "studio.redo",
            keys: "studio.key.redo.keys"
          },
          {
            id: "studioReset",
            name: "studio.reset"
          },
          {
            id: "studioPreview",
            name: "studio.preview"
          },
          {
            id: "studioHelp",
            name: "studio.help",
            keys: "studio.key.help.keys"
          }
        ]
        for (var i = 0; i < buttons.length; i++) {
          var b = buttons[i], button = find(studio, b.id)
          var name = FoamyI18n.t(b.name)
          expect(button && button.visible, b.id + " is there")
          expect(button.text === "", b.id + " is icon-only")
          expect(button.Accessible.name === name && button.Accessible.role === Accessible.Button, b.id + " name " + button.Accessible.name)
          var tip = b.keys ? FoamyI18n.t("studio.withKeys", [name, FoamyI18n.t(b.keys)]) : name
          expect(button.tooltipText === tip, b.id + " tooltip " + button.tooltipText)
        }
        // Redo shows Undo's arrow turned around.
        expect(find(studio, "studioRedo").flipped !== find(studio, "studioUndo").flipped, "Redo's arrow is Undo's mirrored")
        var apply = find(studio, "studioApply")
        expect(apply.text === FoamyI18n.t("studio.apply") && apply.kind === "primary" && apply.Accessible.name === apply.text, "Apply stays a labelled primary button")
        // Help opens and closes the shortcuts.
        find(studio, "studioHelp").clicked()
        expect(studio.shortcutsOpen, "help opens the shortcuts")
        find(studio, "studioHelp").clicked()
        expect(!studio.shortcutsOpen, "and closes them")
        // Undo and redo follow the history.
        expect(!find(studio, "studioUndo").enabled && !find(studio, "studioRedo").enabled && !find(studio, "studioReset").enabled, "nothing to undo or reset")
        studio.commit({
          preset: "zen"
        })
        expect(find(studio, "studioUndo").enabled && find(studio, "studioReset").enabled, "an edit enables undo and reset")
        find(studio, "studioUndo").clicked()
        expectDraft('{"preset":"foamy"}')
        expect(find(studio, "studioRedo").enabled, "redo")
        find(studio, "studioRedo").clicked()
        expectDraft('{"preset":"zen"}')
        next()
      }
    },
    {
      name: "reset: the question",
      wait: 0,
      run: function (next) {
        reset()
        // Saved: zen, dimmed. The draft: corner with a bigger clock.
        studio.savedDraft = {
          preset: "zen",
          background: {
            dim: 0.55
          }
        }
        studio.commit({
          preset: "corner",
          layout: {
            clock: {
              scale: 1.2
            }
          }
        })
        expect(studio.canReset && studio.unapplied && studio.changes > 0, "reset is possible")
        find(studio, "studioReset").clicked()
        var dialog = find(studio, "studioResetDialog")
        expect(studio.resetAsked && dialog.visible && studio.questionOpen, "the question shows")
        expect(dialog.title === FoamyI18n.t("studio.reset.title") && dialog.body === FoamyI18n.t("studio.reset.body", FoamyI18n.t("studio.preset.corner")), "its words")
        expect(find(studio, "studioResetPreset").text === FoamyI18n.t("studio.reset.preset", FoamyI18n.t("studio.preset.corner")), "the preset's choice names it")
        expect(find(studio, "studioResetSaved").activeFocus, "Last saved look has the keyboard")
        expect(!studio.appKey(Qt.Key_Z, Qt.ControlModifier, ""), "keys behind it do nothing")
        // The canvas loads the corner preset's wallpaper in the background:
        // the picture waits for it, so every run shows the same canvas.
        var wallpaper = find(view, "lockWallpaper")
        waitFor(function () {
          return wallpaper.status === Image.Ready
        }, function () {
          return "the canvas's wallpaper (status " + wallpaper.status + ", " + wallpaper.source + ")"
        }, function () {
          capture("studio-reset", next)
        })
      }
    },
    {
      name: "reset: last saved look, preset, undo and Esc",
      wait: 0,
      run: function (next) {
        find(studio, "studioResetSaved").clicked()
        expect(!studio.resetAsked, "answered")
        expectDraft('{"preset":"zen","background":{"dim":0.55}}')
        expect(!studio.unapplied, "the lock's look again")
        studio.undo()
        expectDraft('{"preset":"corner","layout":{"clock":{"scale":1.2}}}')
        studio.requestReset()
        find(studio, "studioResetPreset").clicked()
        expectDraft('{"preset":"corner"}')
        studio.undo()
        expectDraft('{"preset":"corner","layout":{"clock":{"scale":1.2}}}')
        studio.requestReset()
        expect(studio.appKey(Qt.Key_Escape, Qt.NoModifier, "") && !studio.resetAsked, "Esc cancels")
        find(studio, "studioResetCancel").clicked()
        expectDraft('{"preset":"corner","layout":{"clock":{"scale":1.2}}}')
        // The preset without changes, but not the saved look: only that choice.
        studio.commit({
          preset: "corner"
        })
        studio.requestReset()
        expect(!find(studio, "studioResetPreset").enabled && find(studio, "studioResetSaved").enabled, "only the saved look")
        studio.answerReset("cancel")
        // The saved look with changes on its preset: only the preset.
        studio.savedDraft = {
          preset: "corner",
          layout: {
            clock: {
              scale: 1.2
            }
          }
        }
        studio.commit({
          preset: "corner",
          layout: {
            clock: {
              scale: 1.2
            }
          }
        })
        studio.requestReset()
        expect(find(studio, "studioResetPreset").enabled && !find(studio, "studioResetSaved").enabled && find(studio, "studioResetPreset").activeFocus, "only the preset, with the keyboard")
        studio.answerReset("cancel")
        // Neither: nothing to reset.
        studio.savedDraft = {
          preset: "corner"
        }
        studio.commit({
          preset: "corner"
        })
        expect(!studio.canReset && !find(studio, "studioReset").enabled, "nothing to reset")
        studio.requestReset()
        expect(!studio.resetAsked, "and no question")
        next()
      }
    },
    {
      name: "screens: the dropdown with native sizes",
      wait: 0,
      run: function (next) {
        reset()
        var picker = find(studio, "studioMonitor")
        var labels = picker.options.map(function (o) {
          return o.label
        })
        expect(json(picker.options.map(function (o) {
          return o.value
        })) === json(studio.monitors.map(function (m) {
          return m.key
        })), "every size is an entry")
        expect(labels[labels.length - 2] === FoamyI18n.t("studio.monitor.reference", [1280, 720]) && labels[labels.length - 1] === FoamyI18n.t("studio.monitor.reference", [1920, 1080]), "the reference sizes last: " + json(labels))
        expect(picker.value === "reference:1920x1080" && picker.currentLabel() === FoamyI18n.t("studio.monitor.reference", [1920, 1080]), "shows the screen shown")
        // A scaled screen (DP-2 at 125 %): the native pixels from Hyprland, the logical size for the canvas.
        var fake = studio.monitorList([
          {
            name: "DP-2",
            width: 2752,
            height: 1152
          },
          {
            name: "HDMI-A-1",
            width: 1920,
            height: 1080
          },
          {
            name: "",
            width: 800,
            height: 600
          }
        ], {
          "DP-2": {
            width: 3440,
            height: 1440,
            scale: 1.25,
            transform: 0
          },
          "HDMI-A-1": {
            width: 1920,
            height: 1080,
            scale: 1,
            transform: 0
          }
        })
        expect(fake[0].label === FoamyI18n.t("studio.monitor.screenScaled", ["DP-2", 3440, 1440, 125]) && fake[0].width === 2752 && fake[0].height === 1152, "the scaled screen: " + json(fake[0]))
        expect(fake[1].label === FoamyI18n.t("studio.monitor.screen", ["HDMI-A-1", 1920, 1080]), "an unscaled one: " + fake[1].label)
        expect(fake[2].label === FoamyI18n.t("studio.monitor.screen", [FoamyI18n.t("studio.monitor.unnamed", 3), 800, 600]), "an unnamed one: " + fake[2].label)
        // Outside Hyprland the connected screens show their logical size.
        expect(json(studio.sources.nativeMonitors) === "{}", "no Hyprland here: " + json(studio.sources.nativeMonitors))
        var first = studio.monitors[0]
        expect(!first.reference && first.nativeWidth === first.width, "logical without Hyprland: " + json(first))
        // Picking an entry shows that size (at its logical size).
        picker.select("reference:1280x720")
        expect(studio.monitorKey === "reference:1280x720" && canvas.screenWidth === 1280 && canvas.screenHeight === 720, "picked " + studio.monitorKey)
        picker.select(first.key)
        expect(canvas.screenWidth === first.width && canvas.screenHeight === first.height, "a screen at its logical size")
        picker.select("reference:1920x1080")
        expect(canvas.screenWidth === 1920, "back to 1920")
        next()
      }
    },
    {
      name: "the preview states' caption",
      wait: 0,
      run: function (next) {
        var states = find(studio, "studioStates")
        var caption = find(states, "segmentedCaption")
        expect(states.caption === FoamyI18n.t("studio.state.caption") && caption && caption.visible && caption.text === states.caption, "the caption")
        // Inside the group, before the first state (on the reading start).
        var at = caption.mapToItem(states, 0, 0)
        expect(at.x >= 0 && at.x + caption.width <= states.width && at.y >= 0 && at.y + caption.height <= states.height, "inside the group: " + json(at))
        var idle = null
        var row = caption.parent
        for (var i = 0; i < row.children.length; i++)
          if (row.children[i].modelData && row.children[i].modelData.value === "idle")
            idle = row.children[i]
        var idleAt = idle.mapToItem(states, 0, 0).x
        expect(rtl ? at.x > idleAt : at.x < idleAt, "before Idle: " + at.x + " vs " + idleAt)
        next()
      }
    },
    {
      name: "deselect: beside the lock and Esc",
      wait: 0,
      run: function (next) {
        reset()
        studio.selectModule("media")
        var r = canvas.stageRect
        // The letterbox: above the image when it is wider than the canvas, else beside it.
        var outside = r.y > 4 ? Qt.point(r.x + r.width / 2, r.y / 2) : Qt.point(r.x / 2, r.y + r.height / 2)
        expect(r.y > 4 || r.x > 4, "a letterbox around the image: " + json(r))
        expect(!canvas.tapOutside(r.x + r.width / 2, r.y + r.height / 2) && studio.selected === "media", "a tap on the image doesn't deselect")
        expect(canvas.tapOutside(outside.x, outside.y), "a tap beside it does")
        expect(studio.selected === "" && studio.page === "module", "nothing selected")
        expect(!studio.inspector.visible && studio.scenePage.visible && studio.scenePage.page === "look", "the look as a whole")
        expect(find(studio.scenePage, "studioScenePageTitle").text === FoamyI18n.t("studio.look"), "titled")
        expect(find(studio.scenePage, "studioSceneBackgroundSection").visible && find(studio.scenePage, "studioSceneGlassSection").visible && find(studio.scenePage, "studioDim").visible && find(studio.scenePage, "studioSource-omarchy").visible, "background, glass and dim")
        expect(find(canvas, "studioSelection").visible === false, "no selection drawn")
        // Edits from the look's page are one step each, as on the scene pages.
        find(studio.scenePage, "studioDim").committed(0.5)
        expectDraft('{"preset":"foamy","background":{"dim":0.5}}')
        // Keys with nothing selected change nothing.
        var before = Draft.stable(studio.draft)
        expect(!canvas.keyPressed(Qt.Key_Left, Qt.NoModifier) && !canvas.keyPressed(Qt.Key_Delete, Qt.NoModifier), "the canvas ignores them")
        studio.library.keyPressed(Qt.Key_Delete, Qt.NoModifier)
        expect(Draft.stable(studio.draft) === before && studio.history.past.length === 1, "and the library makes no step")
        capture("studio-look", next)
      }
    },
    {
      name: "deselect: Esc",
      wait: 0,
      run: function (next) {
        find(studio.library, "studioLibrary-status").clicked()
        expect(studio.selected === "status" && studio.inspector.visible, "a click selects again")
        expect(studio.appKey(Qt.Key_Escape, Qt.NoModifier, "") && studio.selected === "" && studio.scenePage.page === "look", "Esc deselects")
        expect(!studio.appKey(Qt.Key_Escape, Qt.NoModifier, ""), "Esc with nothing selected is left alone")
        // A scene page is still chosen from the library.
        find(studio.library, "studioSceneGlass").clicked()
        expect(studio.scenePage.page === "glass" && !find(studio.scenePage, "studioSceneBackgroundSection").visible, "the glass page")
        canvas.selectRequested("clock")
        expect(studio.selected === "clock" && studio.inspector.visible, "selecting on the canvas")
        next()
      }
    },
    {
      name: "tips: pinned to the sidebar's bottom edge",
      wait: 0,
      run: function (next) {
        reset()
        var tips = find(studio, "studioTips")
        var pane = tips.parent
        var bottom = tips.mapToItem(null, 0, tips.height).y, paneBottom = pane.mapToItem(null, 0, pane.height).y
        expect(near(bottom, paneBottom, 0.5) && near(tips.width, pane.width, 0.5), "the card's bottom edge is the pane's: " + bottom + " vs " + paneBottom)
        var list = studio.library.flickable
        var listBottom = list.mapToItem(null, 0, list.height).y, tipsTop = tips.mapToItem(null, 0, 0).y
        expect(listBottom <= tipsTop && list.clip, "the list ends above it: " + listBottom + " vs " + tipsTop)
        // Short: the list scrolls, the card stays.
        var shortHeight = Math.max(80, list.contentHeight / 2)
        studio.library.anchors.bottom = undefined
        studio.library.height = shortHeight + list.y
        var lastScene = find(studio.library, "studioSceneGlass")
        lastScene.forceActiveFocus(Qt.TabFocusReason)
        expect(list.contentY > 0 && near(tips.mapToItem(null, 0, tips.height).y, paneBottom, 0.5), "scrolled to the focused row: " + list.contentY)
        find(studio.library, "studioLibrary-clock").forceActiveFocus(Qt.TabFocusReason)
        var clockRow = find(studio.library, "studioLibrary-clock")
        expect(clockRow.mapToItem(list, 0, 0).y >= 0, "and back to the first module: " + list.contentY)
        studio.library.anchors.bottom = tips.top
        canvas.forceActiveFocus()
        next()
      }
    },
    {
      name: "tips: one at a time, previous and next, remembered",
      wait: 0,
      run: function (next) {
        var tips = find(studio, "studioTips")
        var sources = studio.sources
        // No state file yet: the first tip, Mugshot.
        expect(sources.stateKnown && tips.current === "mugshot" && tips.index === 0, "the first tip: " + tips.current)
        var count = find(tips, "studioTipCount")
        expect(count.text === FoamyI18n.t("studio.tip.count", [FoamyI18n.number(1, 0), FoamyI18n.number(tips.ids.length, 0)]), "count " + count.text)
        var height = tips.height
        find(tips, "studioTipNext").clicked()
        // The essentials only: the account picture, dragging, zones.
        expect(JSON.stringify(tips.ids) === '["mugshot","drag","keys"]', "the tips: " + JSON.stringify(tips.ids))
        expect(tips.current === "drag" && find(tips, "studioTipText").text === FoamyI18n.t("studio.tip.drag"), "next: " + tips.current)
        expect(tips.height === height, "the card keeps its height")
        // Previous and next sit under the tip, small and without a surface.
        var previous = find(tips, "studioTipPrevious"), text = find(tips, "studioTipText")
        expect(previous.mapToItem(null, 0, 0).y >= text.mapToItem(null, 0, text.height).y && previous.height === FoamyStyle.actionSize && previous.color.a === 0, "ghost buttons under the text")
        find(tips, "studioTipPrevious").clicked()
        find(tips, "studioTipPrevious").clicked()
        expect(tips.current === tips.ids[tips.ids.length - 1], "previous wraps to the last: " + tips.current)
        find(tips, "studioTipNext").clicked()
        find(tips, "studioTipNext").clicked()
        expect(tips.current === "drag", "next wraps to the start: " + tips.current)
        for (var i = 0; i < tips.ids.length; i++)
          expect(tips.tipText(tips.ids[i]) !== "" && tips.tipText(tips.ids[i]).indexOf("studio.") !== 0, "words for " + tips.ids[i])
        waitFor(function () {
          return readFile(sources.statePath).indexOf('"tip":"drag"') !== -1
        }, "the state file", function () {
          expect(JSON.parse(readFile(sources.statePath)).version === 1, "versioned")
          // Read back on the next start (the file's text, as loaded).
          sources.applyState('{"version":1,"tip":"keys"}')
          expect(tips.current === "keys", "a remembered tip: " + tips.current)
          sources.applyState('{"version":1,"tip":"../nope"}')
          sources.applyState('not json')
          expect(tips.current === "keys", "a bad state file changes nothing")
          sources.applyState('{"version":1,"tip":"gone"}')
          expect(tips.current === "mugshot", "an unknown tip shows the first")
          capture("studio-tips", next)
        })
      }
    },
    {
      name: "tips: Mugshot, absent and present",
      wait: 0,
      run: function (next) {
        var tips = find(studio, "studioTips")
        var sources = studio.sources
        var fakeMugshot = test.out + "/bin/mugshot";
        waitFor(function () {
          return !sources.mugshotChecking
        }, "the first check", function () {
          // Never the real one here.
          sources.mugshotPath = test.out + "/no-such-mugshot"
          sources.checkMugshot()
          waitFor(function () {
            return !sources.mugshotChecking
          }, "the check", function () {
            expect(!sources.mugshotAvailable && find(tips, "studioTipAction") === null && sources.openMugshot === undefined, "no button, nothing to start")
            expect(find(tips, "studioTipText").text === FoamyI18n.t("studio.tip.mugshotMissing"), "the tip says how to install it")
            shellLine.line = "mkdir -p \"$1\" && printf '%s\\n' '#!/bin/bash' 'echo ran > \"$0.ran\"' > \"$2\" && chmod 755 \"$2\""
            shellLine.command = ["bash", "-c", shellLine.line, "fake-mugshot", test.out + "/bin", fakeMugshot]
            shellLine.running = true
            waitFor(function () {
              return !shellLine.running && readFile(fakeMugshot).indexOf("ran") !== -1
            }, "the fake Mugshot", function () {
              sources.mugshotPath = fakeMugshot
              sources.checkMugshot()
              waitFor(function () {
                return !sources.mugshotChecking
              }, "the check", function () {
                expect(sources.mugshotAvailable && find(tips, "studioTipText").text === FoamyI18n.t("studio.tip.mugshot"), "installed: the tip names it")
                expect(find(tips, "studioTipAction") === null && readFile(fakeMugshot + ".ran") === "", "words only: nothing to press, nothing started")
                sources.mugshotPath = test.out + "/no-such-mugshot"
                sources.checkMugshot()
                waitFor(function () {
                  return !sources.mugshotChecking
                }, "the check", next)
              })
            })
          })
        })
      }
    },
    // --- saving ---------------------------------------------------------------
    {
      name: "the saved look and the draft on open",
      wait: 0,
      run: function (next) {
        reset()
        // shell.json has the lock's entry without look keys: the default.
        expect(Draft.same(studio.savedDraft, {
          preset: "foamy"
        }), "saved look " + json(studio.savedDraft))
        expect(studio.session === "ready" && !studio.unapplied && !studio.canApply, "no changes: nothing to apply")
        var status = find(studio, "studioStatus")
        expect(status && status.text === "", "nothing to say while the lock screen has the look: " + (status ? status.text : "none"))
        // The canvas moves only while the window can be seen (shell.qml's
        // binding) and has the keyboard.
        expect(view.displayAwake, "the shown, active window's canvas moves")
        studio.awake = false
        expect(!view.displayAwake, "a hidden window's canvas stands still")
        studio.awake = Qt.binding(function () {
          return window.visible && !window.minimized
        })
        expect(view.displayAwake, "and moves again when shown")
        // A look with lists (status items, a shape): Qt hands lists that come
        // through a signal back as sequence wrappers, which the look parser
        // rejects unless the app copies them.
        test.saved.listLook = {
          preset: "zen",
          layout: {
            status: {
              items: ["keyboard", "battery"]
            }
          },
          background: {
            shapes: [Draft.aroundShape("clock")]
          }
        }
        studio.commit(test.saved.listLook)
        expect(studio.unapplied && status.text === FoamyI18n.t("studio.unsaved") && status.kind === "warning", "an edit warns: " + status.text + " " + status.kind)
        waitFor(function () {
          return studio.sources.draftIdle && readFile(test.draftPath).indexOf('"keyboard"') !== -1
        }, "the draft written after an edit", next, 5000)
      }
    },
    {
      name: "the draft file holds the look and its undo steps",
      wait: 0,
      run: function (next) {
        var stored = JSON.parse(readFile(test.draftPath))
        expect(stored.version === 1 && Draft.same(stored.look, test.saved.listLook), "look " + json(stored.look))
        expect(stored.history.length >= 1 && Draft.same(stored.history[stored.history.length - 1], {
          preset: "foamy"
        }), "history " + json(stored.history))
        next()
      }
    },
    {
      name: "a draft that differs asks on open",
      wait: 0,
      run: function (next) {
        // As on a new start: the draft on disk and shell.json are read again.
        studio.history = Draft.history({
          preset: "foamy"
        })
        studio.session = "loading"
        studio.draftReport = null
        studio.sources.loadDraft()
        waitFor(function () {
          return studio.session === "ask"
        }, "the question", function () {
          var dialog = find(studio, "studioRestoreDialog")
          expect(dialog && dialog.visible && studio.questionOpen, "the restore question shows")
          // The look with its lists, not the default it falls back to.
          expect(Draft.same(studio.draft, test.saved.listLook), "the draft shows behind it: " + json(studio.draft))
          expect(Draft.canUndo(studio.history), "with its undo steps")
          expect(find(studio, "studioRestoreContinue").activeFocus, "Continue editing has the keyboard")
          expect(!studio.appKey(Qt.Key_Z, Qt.ControlModifier, "") && Draft.same(studio.draft, test.saved.listLook), "keys behind it do nothing")
          capture("studio-restore", next)
        })
      }
    },
    {
      name: "start from saved deletes the draft",
      wait: 0,
      run: function (next) {
        find(studio, "studioRestoreSaved").clicked()
        expect(studio.session === "ready" && Draft.same(studio.draft, {
          preset: "foamy"
        }) && !Draft.canUndo(studio.history), "from the saved look")
        waitFor(function () {
          return studio.sources.draftIdle && !hasDraft()
        }, "the draft deleted", next)
      }
    },
    {
      name: "continue editing keeps it",
      wait: 0,
      run: function (next) {
        studio.commit({
          preset: "corner"
        })
        waitFor(function () {
          return studio.sources.draftIdle && hasDraft()
        }, "the draft written", function () {
          studio.history = Draft.history({
            preset: "foamy"
          })
          studio.session = "loading"
          studio.draftReport = null
          studio.sources.loadDraft()
          waitFor(function () {
            return studio.session === "ask"
          }, "the question", function () {
            // Esc keeps it too.
            expect(studio.appKey(Qt.Key_Escape, Qt.NoModifier, ""), "Esc answers")
            expect(studio.session === "ready" && Draft.same(studio.draft, {
              preset: "corner"
            }) && hasDraft(), "continuing: " + json(studio.draft))
            next()
          })
        })
      }
    },
    {
      name: "the lock's own look with undo steps doesn't ask",
      wait: 0,
      run: function (next) {
        studio.commit({
          preset: "foamy"
        })
        waitFor(function () {
          return studio.sources.draftIdle && readFile(test.draftPath).indexOf('"look":{"preset":"foamy"}') !== -1
        }, "the draft written", function () {
          studio.history = Draft.history({
            preset: "zen"
          })
          studio.session = "loading"
          studio.draftReport = null
          studio.sources.loadDraft()
          waitFor(function () {
            return studio.session !== "loading"
          }, "the start", function () {
            expect(studio.session === "ready" && Draft.same(studio.draft, {
              preset: "foamy"
            }) && Draft.canUndo(studio.history), "the same look starts with its steps: " + json(studio.history))
            next()
          })
        })
      }
    },
    {
      name: "a corrupt draft is reported once",
      wait: 0,
      run: function (next) {
        reset()
        writeFile(test.draftPath, "{ not a draft")
        studio.session = "loading"
        studio.draftReport = null
        studio.sources.loadDraft()
        waitFor(function () {
          return studio.session === "ready"
        }, "the start", function () {
          expect(noticeIs(FoamyI18n.t("studio.draft.corrupt"), "warning"), "notice " + json(studio.notice))
          expect(Draft.same(studio.draft, {
            preset: "foamy"
          }), "from the saved look")
          expect(readFile(test.draftPath.replace("studio-draft.json", "studio-draft.corrupt.json")).indexOf("not a draft") !== -1, "set aside")
          expect(!hasDraft(), "the broken file is gone")
          studio.commit({
            preset: "zen"
          })
          expect(studio.notice === null, "an edit clears it")
          // A helper that can't start, or another failure, never stops the app.
          studio.sources.applyDraft("draft-save", 127, "")
          expect(noticeIs(FoamyI18n.t("studio.draft.saveFailed", FoamyI18n.t("studio.helperUnavailable")), "warning"), "save failed: " + json(studio.notice))
          next()
        })
      }
    }
  ].concat(applyCases.map(function (c, index) {
    return {
      name: "apply: " + c.mode,
      wait: 0,
      run: function (next) {
        applyCase(index, next)
      }
    }
  })).concat([
    {
      name: "apply: answers without the fake",
      wait: 0,
      run: function (next) {
        reset()
        unappliedEdit(0.5)
        var entry = Draft.ordered(studio.draft)
        studio.sources.applyApply(127, "", entry)
        expect(noticeIs(FoamyI18n.t("studio.helperUnavailable"), "error"), "unavailable: " + json(studio.notice))
        studio.sources.applyApply(1, '{"ok":false,"code":"INVALID_REQUEST","error":"the look isn\'t JSON"}', entry)
        expect(noticeIs(FoamyI18n.t("studio.result.error", "INVALID_REQUEST"), "error"), "refused: " + json(studio.notice))
        studio.sources.applyApply(0, '{"ok":false,"result":"no-omarchy-shell","message":"omarchy-shell isn\'t installed.","confirmed":true,"attempts":0}', entry)
        expect(noticeIs(FoamyI18n.t("studio.result.no-omarchy-shell"), "error"), "no omarchy-shell: " + json(studio.notice))
        expect(studio.unapplied && Draft.same(studio.savedDraft, {
          preset: "foamy"
        }), "nothing saved")
        next()
      }
    },
  ]).concat(userPresetSteps()).concat([
    {
      name: "a problem only at a reference size warns and keeps Apply",
      wait: 0,
      run: function (next) {
        reset()
        // The connected screen and a reference size a quarter lower: the
        // larger media fits the screen, not the reference.
        var screen = studio.monitors[0]
        expect(!screen.reference, "a connected screen: " + json(screen))
        studio.checker.sizes = [screen,
          {
            key: "reference:test",
            label: "test",
            reference: true,
            width: screen.width,
            height: Math.round(screen.height * 0.75)
          }
        ]
        studio.commit({
          preset: "foamy",
          layout: {
            media: {
              scale: 2
            }
          }
        })
        waitFor(function () {
          return !studio.checker.pending
        }, "the checker", function () {
          var problems = studio.checker.problems
          expect(problems.length > 0 && problems.every(function (p) {
            return p.reference && p.key === "reference:test"
          }), "a problem at the reference size only: " + json(problems))
          expect(!studio.applyBlocked && studio.canApply && find(studio, "studioApply").enabled, "Apply stays: " + [studio.applyBlocked, studio.canApply])
          // It shows, in the warning colour.
          var bar = find(studio, "studioProblems")
          expect(bar.visible && Qt.colorEqual(bar.border.color, FoamyPalette.warning) && bar.Accessible.name === studio.problemText(problems[0]), "the warning shows: " + [bar.visible, bar.border.color, bar.Accessible.name])
          studio.checker.sizes = Qt.binding(function () {
            return studio.monitors
          })
          reset()
          next()
        })
      }
    },
    {
      name: "status texts read in a theme with a dim red",
      wait: 0,
      run: function (next) {
        reset()
        // The red of the kit's tests/fixtures/themes/dim-red.toml. Only the
        // red line of the harness's theme changes: the host's Commons.Color
        // reads colors.toml once at start (a theme switch reaches it over
        // IPC), while FoamyPalette watches the file. So the surfaces stay
        // the harness's and only the status colours take the dim red.
        var dimRed = "#a54242"
        var home = Quickshell.env("HOME")
        var themeFile = FoamyPalette.themePath
        // It writes this file: never one outside the run's own HOME.
        expect(home !== "" && themeFile.indexOf(home + "/") === 0, "the theme under the harness's HOME " + home + ": " + themeFile)
        var original = readFile(themeFile)
        var dim = original.replace(/^red = "#[0-9a-fA-F]{6}"$/m, 'red = "' + dimRed + '"')
        expect(original !== "" && dim !== original, "a red line in the harness's theme at " + themeFile)
        var saved = json(FoamyPalette.theme)
        var savedColors = [FoamyPalette.background, FoamyPalette.text, FoamyPalette.error, FoamyPalette.warning]
        function colorsBack() {
          var now = [FoamyPalette.background, FoamyPalette.text, FoamyPalette.error, FoamyPalette.warning]
          return now.every(function (c, i) {
            return Qt.colorEqual(c, savedColors[i])
          })
        }
        function reads(what, color, surface) {
          var ratio = FoamyPalette.contrastRatio(color, surface)
          expect(ratio >= 4.5, what + " reads: " + color + " on " + surface + " " + ratio.toFixed(2) + ":1")
        }
        writeFile(themeFile, dim)
        waitFor(function () {
          return FoamyPalette.theme.red === dimRed && Qt.colorEqual(FoamyPalette.error, dimRed)
        }, "the dim red", function () {
          expect(Qt.colorEqual(FoamyPalette.background, savedColors[0]) && Qt.colorEqual(FoamyPalette.text, savedColors[1]), "the surfaces are the harness's: " + [FoamyPalette.background, FoamyPalette.text])
          // The header's status line, on the header's fill.
          var header = find(studio, "studioHeader").color
          var raw = FoamyPalette.contrastRatio(FoamyPalette.error, header)
          expect(raw < 4.5, "the dim red doesn't read raw on the header: " + raw.toFixed(2))
          studio.notice = {
            kind: "error",
            text: "failed"
          }
          var status = find(studio, "studioStatus")
          expect(status.kind === "error", "an error line: " + status.kind)
          reads("the error line on the header", status.color, header)
          studio.notice = null
          // A chooser that failed, on the inspector pane's fill.
          var pane = find(studio, "studioInspectorPane").color
          find(studio.library, "studioSceneBackground").clicked()
          studio.sources.applyPick(127, "")
          var pictureProblem = find(studio.scenePage, "studioPictureProblem")
          expect(pictureProblem.visible && pictureProblem.text !== "", "the chooser's problem shows: " + pictureProblem.text)
          reads("the chooser's problem on the inspector", pictureProblem.color, pane)
          studio.sources.applyPick(0, '{"ok":true,"cancelled":true}')
          reset()
          // A blocking problem (as in "problems on every size"): the note's
          // edge and its first line, on its tint over the window's background.
          studio.commit({
            preset: "foamy",
            layout: {
              status: {
                offset: {
                  x: -0.4,
                  y: 0.07
                }
              }
            }
          })
          waitFor(function () {
            return !studio.checker.pending
          }, "the checker", function () {
            var bar = find(studio, "studioProblems")
            var line = find(bar, "studioProblemLine")
            expect(studio.applyBlocked && bar.visible && line !== null, "a blocking problem shows: " + [studio.applyBlocked, bar.visible])
            var ground = Qt.tint(FoamyPalette.background, bar.color)
            reads("the note's edge", bar.border.color, ground)
            reads("the note's first line", line.color, ground)
            reset()
            writeFile(themeFile, original)
            // The next step starts with the harness's theme and no problem.
            waitFor(function () {
              return json(FoamyPalette.theme) === saved && colorsBack() && !studio.checker.pending && studio.checker.problems.length === 0
            }, "the harness's theme back, no problem", next)
          })
        })
      }
    },
    {
      name: "preview full screen",
      wait: 0,
      run: function (next) {
        reset()
        setMode("ok")
        unappliedEdit(0.45)
        var before = fakeCalls()
        var status = find(studio, "studioStatus")
        studio.previewFull()
        // Opening says nothing; the unsaved warning stays.
        expect(studio.notice && studio.notice.kind === "busy" && status.text === FoamyI18n.t("studio.unsaved"), "opening: " + json(studio.notice) + " " + status.text)
        waitFor(function () {
          return !studio.sources.previewing && studio.notice && studio.notice.kind !== "busy"
        }, "the preview", function () {
          // Shown: no words about it in the header, only the unsaved warning,
          // on the start side right after Reset.
          expect(noticeIs("", "ok") && status.text === FoamyI18n.t("studio.unsaved") && status.kind === "warning", "notice " + json(studio.notice) + ", status " + status.text)
          var reset = find(studio, "studioReset")
          var preview = find(studio, "studioPreview")
          var resetEnd = reset.mapToItem(studio, 0, 0).x + (studio.rightToLeft ? 0 : reset.width)
          var statusAt = status.mapToItem(studio, 0, 0).x
          var textStart = studio.rightToLeft ? statusAt + status.width - status.contentWidth : statusAt
          expect(status.horizontalAlignment === Text.AlignLeft && status.effectiveHorizontalAlignment === (studio.rightToLeft ? Text.AlignRight : Text.AlignLeft), "start-aligned: " + status.effectiveHorizontalAlignment)
          expect(studio.rightToLeft ? (statusAt + status.width <= resetEnd + 1 && statusAt + status.width >= resetEnd - 3 * FoamyStyle.gap && preview.mapToItem(studio, 0, 0).x + preview.width <= statusAt + 1) : (statusAt >= resetEnd - 1 && statusAt <= resetEnd + 3 * FoamyStyle.gap && preview.mapToItem(studio, 0, 0).x >= statusAt + status.width - 1), "the warning follows Reset: reset ends " + resetEnd + ", status at " + statusAt + " (" + status.width + "), text from " + textStart)
          var args = fakeCall(fakeCalls())
          expect(fakeCalls() - before === 1 && args[0] === "foamy.lock" && args[1] === "previewLook" && args[2] === JSON.stringify(Draft.ordered(studio.draft)), "the call: " + json(args))
          expect(studio.unapplied && Draft.same(studio.savedDraft, {
            preset: "foamy"
          }), "a preview saves nothing")
          setMode("locked")
          studio.previewFull()
          waitFor(function () {
            return !studio.sources.previewing && studio.notice.kind !== "busy"
          }, "the preview", function () {
            expect(noticeIs(FoamyI18n.t("studio.result.locked.preview"), "warning"), "locked: " + json(studio.notice))
            setMode("not-running")
            studio.previewFull()
            waitFor(function () {
              return !studio.sources.previewing && studio.notice.kind !== "busy"
            }, "the preview", function () {
              expect(noticeIs(FoamyI18n.t("studio.result.not-running"), "error"), "not running: " + json(studio.notice))
              studio.sources.applyPreview(124, "", "")
              expect(noticeIs(FoamyI18n.t("studio.result.not-responding"), "warning"), "timed out: " + json(studio.notice))
              studio.sources.applyPreview(127, "", "bash: omarchy-shell: No such file or directory")
              expect(noticeIs(FoamyI18n.t("studio.result.no-omarchy-shell"), "error"), "missing: " + json(studio.notice))
              next()
            })
          })
        })
      }
    },
    {
      name: "quitting without changes",
      wait: 0,
      run: function (next) {
        reset()
        var quits = test.caughtQuits
        expect(studio.appKey(Qt.Key_Q, Qt.ControlModifier, "") && !studio.quitAsked, "Ctrl+Q doesn't ask")
        waitFor(function () {
          return test.caughtQuits === quits + 1
        }, "the quit", next, 4000)
      }
    },
    {
      name: "quitting with changes asks",
      wait: 0,
      run: function (next) {
        reset()
        unappliedEdit(0.55)
        waitFor(settled, "the checker", function () {
          var quits = test.caughtQuits
          expect(studio.appKey(Qt.Key_Q, Qt.ControlModifier, "") && studio.quitAsked, "Ctrl+Q asks")
          expect(find(studio, "studioQuitDialog").visible && find(studio, "studioQuitApply").activeFocus, "Apply and quit has the keyboard")
          expect(test.caughtQuits === quits, "not yet")
          capture("studio-quit", next)
        })
      }
    },
    {
      name: "quit: cancel, and closing the window keeps the draft and quits",
      wait: 0,
      run: function (next) {
        expect(studio.appKey(Qt.Key_Escape, Qt.NoModifier, "") && !studio.quitAsked, "Esc cancels")
        var quits = test.caughtQuits
        // A closed FloatingWindow doesn't map again, so there is nowhere to ask.
        window.closed()
        expect(!studio.quitAsked, "closing doesn't ask")
        waitFor(function () {
          return test.caughtQuits === quits + 1
        }, "the quit", function () {
          expect(studio.sources.draftIdle && hasDraft(), "the draft kept")
          // Caught, not ended: back to editing for the next steps.
          studio.quitting = false
          studio.quitDone = false
          next()
        })
      }
    },
    {
      name: "quit: apply fails, nothing quits",
      wait: 0,
      run: function (next) {
        setMode("locked")
        var quits = test.caughtQuits
        studio.requestQuit()
        find(studio, "studioQuitApply").clicked()
        waitFor(function () {
          return !studio.sources.applying && !studio.quitAsked
        }, "the apply", function () {
          expect(noticeIs(FoamyI18n.t("studio.result.locked.apply"), "warning") && test.caughtQuits === quits && !studio.quitting, "the problem shows and the app stays: " + json(studio.notice))
          next()
        })
      }
    },
    {
      name: "quit: apply and quit",
      wait: 0,
      run: function (next) {
        setMode("ok")
        var quits = test.caughtQuits
        var sent = studio.draft
        studio.requestQuit()
        find(studio, "studioQuitApply").clicked()
        waitFor(function () {
          return test.caughtQuits === quits + 1
        }, "the quit", function () {
          expect(Draft.same(studio.savedDraft, sent) && !hasDraft(), "applied, the draft deleted")
          next()
        })
      }
    },
    {
      name: "quit: discard deletes the draft",
      wait: 0,
      run: function (next) {
        reset()
        unappliedEdit(0.65)
        waitFor(function () {
          return settled() && studio.sources.draftIdle && hasDraft()
        }, "the draft", function () {
          var quits = test.caughtQuits
          studio.requestQuit()
          find(studio, "studioQuitDiscard").clicked()
          waitFor(function () {
            return test.caughtQuits === quits + 1
          }, "the quit", function () {
            expect(!hasDraft(), "the draft is deleted")
            next()
          })
        })
      }
    },
    {
      name: "screens plugged in and out during a check",
      wait: 0,
      run: function (next) {
        reset()
        studio.commit({
          preset: "foamy",
          layout: {
            status: {
              offset: {
                x: -0.4,
                y: 0.07
              }
            }
          }
        })
        var all = studio.monitors
        var extra = {
          key: "screen:HDMI-A-9",
          name: "HDMI-A-9",
          label: "HDMI-A-9 · 1280 × 1024",
          reference: false,
          width: 1280,
          height: 1024
        }
        // Mid-debounce: one screen gone, then a new one, then a check at once.
        studio.checker.sizes = all.slice(1)
        studio.checker.sizes = all.slice(1).concat([extra])
        studio.checker.check()
        studio.monitorKey = "screen:gone"
        expect(studio.monitor.key === all[0].key, "a gone screen falls back to the first: " + studio.monitor.key)
        waitFor(function () {
          return !studio.checker.pending
        }, "the check", function () {
          var keys = studio.checker.sizes.map(function (s) {
            return s.key
          })
          var problems = studio.checker.problems
          expect(problems.length > 0 && problems.every(function (p) {
            return keys.indexOf(p.key) !== -1
          }), "problems only for screens there: " + json(problems))
          expect(problems.some(function (p) {
            return p.key === extra.key && p.width === 1280
          }), "the new screen is checked at its size")
          studio.checker.sizes = Qt.binding(function () {
            return studio.monitors
          })
          studio.monitorKey = "reference:1920x1080"
          reset()
          next()
        })
      }
    }
  ]).concat(loginSteps()).concat([
    {
      name: "raise over IPC",
      wait: 300,
      run: function (next) {
        console.info("STUDIO_IPC_WAIT")
        test.saved.ipcTries = 0
        next()
      }
    },
    {
      name: "the harness raised the window",
      wait: 0,
      run: function (next) {
        ipcDone.reload()
        var text = String(ipcDone.text() || "").trim()
        if (text === "") {
          if (++test.saved.ipcTries > 100)
            fail("no IPC result from the harness")
          runner.interval = 200
          runner.restart()
          return
        }
        expect(text === "raised", "studio raise answered " + JSON.stringify(text))
        expect(window.visible, "the window stays shown")
        next()
      }
    }
  ])

  Timer {
    id: runner
    interval: 100
    running: test.studio !== null && !test.done
    onTriggered: {
      if (test.at >= test.steps.length) {
        test.done = true
        console.info("STUDIO_PASS")
        Qt.quit()
        return
      }
      var step = test.steps[test.at]
      test.label = step.name
      running = false
      try {
        step.run(function () {
          ok(step.name)
          test.at++
          var following = test.steps[test.at]
          runner.interval = following ? Math.max(1, following.wait) : 1
          runner.restart()
        })
      } catch (error) {
        test.fail(error + (error.stack ? "\n" + error.stack : ""))
      }
    }
  }
}
