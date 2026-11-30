import QtQuick

// tests/greeter.sh's MainScript: the theme's real Main.qml at the asked
// size, driven into the asked state, checked, and saved as a PNG;
// tests/greeter.sh then stops the greeter (its QML can't quit it). The
// test's theme.conf holds the state (its test* keys, which only
// tests/greeter.sh writes) beside the snapshot. sddm-greeter-qt6
// --test-mode has no last user and no daemon (sddm.login() answers
// nothing), so Main.qml logs in the snapshot's user, the real name is set
// on the view here (userModel has no such user), and a refused password is
// SDDM's loginFailed signal, emitted here.
//
// Each problem is a GREETER_FAIL line, printed with the GREETER_SHOT line
// once the picture is saved, so a failed run keeps its picture.
Item {
  id: shot

  readonly property var settings: config
  readonly property var greeter: sddm
  readonly property int shotWidth: Number(shot.settings.testWidth) || 1920
  readonly property int shotHeight: Number(shot.settings.testHeight) || 1080
  readonly property string out: String(shot.settings.testOut || "")
  // Extra milliseconds before the picture once the layout is still (the
  // Wayland run draws on the GPU); none offscreen.
  readonly property int settle: Number(shot.settings.testSettle) || 0
  // What tests/greeter.sh put in theme.conf: good, broken or none.
  readonly property string snapshotKind: String(shot.settings.testSnapshot || "")
  readonly property var main: loader.item

  // "start" until the first geometry check has run, "state" until the
  // driven state has been checked again, then "done".
  property string stage: "start"
  property bool pendingSeen: false
  property int stillTicks: 0

  function findNamed(item, name) {
    if (!item)
      return null
    if (item.objectName === name)
      return item
    for (let i = 0; i < item.children.length; i++) {
      const found = findNamed(item.children[i], name)
      if (found)
        return found
    }
    return null
  }

  function imagesLoading(item) {
    if (!item)
      return false
    if (item.fillMode !== undefined && item.status === Image.Loading)
      return true
    for (let i = 0; i < item.children.length; i++) {
      if (imagesLoading(item.children[i]))
        return true
    }
    return false
  }

  function drive(view) {
    view.userDisplayName = String(shot.settings.testRealName || "")
    if (shot.settings.testFailed === "true") {
      view.passwordTextEdited("wrong password")
      view.submitCurrentPassword()
      // SDDM's own answer, as the daemon sends it.
      shot.greeter.loginFailed()
    } else if (shot.settings.testTyped === "true") {
      view.passwordTextEdited("typed")
    }
    console.log("GREETER_STATE preset=" + view.effectiveLook.preset + " fallback=" + view.fallbackPreset + " primary=" + view.primary + " size=" + view.width + "x" + view.height + " user=" + view.userName)
  }

  // What the login screen shows that it must not, as reasons.
  function problems(view) {
    const found = []
    const expect = (ok, reason) => {
      if (!ok)
        found.push(reason)
    }
    // The field is always there, whatever the snapshot holds.
    const input = shot.findNamed(view, "passwordInput")
    if (!input) {
      found.push("no password field")
    } else {
      const at = input.mapToItem(view, 0, 0)
      expect(input.visible, "the password field is hidden")
      expect(at.x >= 0 && at.y >= 0 && at.x + input.width <= view.width && at.y + input.height <= view.height, "the password field is off the screen: " + [at.x, at.y, input.width, input.height].join(","))
    }
    // The field shows: its chrome, and the login hint while nothing is typed.
    const field = shot.findNamed(view, "inputField")
    expect(field && field.chromeShown, "the password field shows nothing")
    if (shot.settings.testFailed !== "true" && shot.settings.testTyped !== "true") {
      const hint = shot.findNamed(view, "unlockHintText")
      const strings = shot.snapshotKind === "good" ? JSON.parse(String(shot.settings.snapshot)).strings : {}
      const wanted = strings["Enter password"] || "Enter password"
      expect(hint && hint.visible && hint.text === wanted, "the hint shows " + (hint && hint.visible ? JSON.stringify(hint.text) : "nothing") + ", not " + JSON.stringify(wanted))
    }
    // The greeter has no data for these, so they never show.
    for (const name of ["media", "status", "weather"]) {
      const item = view.elementItem(name)
      expect(item && !item.visible, name + " is shown")
    }
    // The look shown fits, the default look too.
    expect(view.fallbackPreset === "", "the look fell back to " + view.fallbackPreset)
    expect(view.geometryProblemCode === "", "geometry problem " + view.geometryProblemCode)
    const error = String(shot.main.parsed.error)
    if (shot.snapshotKind === "good") {
      const wanted = JSON.parse(String(shot.settings.snapshot)).look.preset
      expect(error === "", "a good snapshot was refused: " + error)
      expect(view.effectiveLook.preset === wanted, "shows " + view.effectiveLook.preset + ", not the snapshot's " + wanted)
      // No last user in --test-mode: the snapshot's user logs in, with its avatar.
      expect(view.userName === "ada", "logs in " + view.userName + ", not the snapshot's user")
      expect(view.avatarPath !== "", "the snapshot's avatar is not shown")
    } else if (shot.snapshotKind === "broken" || shot.snapshotKind === "none") {
      expect(error !== "", "a " + shot.snapshotKind + " snapshot was read without an error")
      expect(view.effectiveLook.preset === "foamy", "a " + shot.snapshotKind + " snapshot shows " + view.effectiveLook.preset + ", not the default look")
      expect(view.userName !== "", "a " + shot.snapshotKind + " snapshot logs in nobody")
    } else {
      found.push("theme.conf's testSnapshot is not good, broken or none: " + shot.snapshotKind)
    }
    // Under software rendering MultiEffect draws nothing, so a shown avatar
    // must keep visible rendered content (the fallback initial or a clipped image).
    const account = view.elementItem("account")
    const avatar = shot.findNamed(account, "avatar")
    if (account && account.visible && avatar && avatar.visible) {
      const software = shot.GraphicsInfo.api === GraphicsInfo.Software
      let drawn = false
      for (let i = 0; i < avatar.children.length; i++) {
        const child = avatar.children[i]
        if (!child.visible)
          continue
        if (child.maskEnabled !== undefined) {
          expect(!software, "the avatar enables MultiEffect under software rendering")
          if (!software)
            drawn = true
        } else if (child.paintedWidth !== undefined && child.paintedWidth > 0 && child.paintedHeight > 0) {
          drawn = true
        } else if (child.fillMode !== undefined && child.status === Image.Ready) {
          drawn = true
        }
      }
      expect(drawn, "the avatar draws neither photo nor initial")
    }
    if (shot.settings.testFailed === "true") {
      expect(view.failedAttempts === 1, "failed attempts " + view.failedAttempts + " after one refusal")
      expect(view.failureMessage === "Authentication failed", "failure message: " + view.failureMessage)
      expect(view.authenticatingPassword === false, "still checking the password after the refusal")
    } else if (shot.settings.testTyped === "true") {
      expect(view.passwordText === "typed", "the field holds " + JSON.stringify(view.passwordText))
    }
    return found
  }

  function finish(view) {
    console.log("GREETER_GEOMETRY problem=" + view.geometryProblemCode + " fallback=" + view.fallbackPreset)
    const account = view.elementItem("account")
    const avatar = shot.findNamed(account, "avatar")
    if (account && account.visible && avatar && avatar.visible) {
      const at = avatar.mapToItem(view, 0, 0)
      const inset = Math.round(avatar.width * 0.25)
      const inner = Math.max(1, Math.round(avatar.width - 2 * inset))
      console.log("GREETER_AVATAR " + inner + "x" + inner + "+" + Math.round(at.x + inset) + "+" + Math.round(at.y + inset))
    }
    // A check that throws still fails the run and keeps the picture.
    let failures
    try {
      failures = shot.problems(view).map(reason => "GREETER_FAIL " + reason + "\n").join("")
    } catch (error) {
      failures = "GREETER_FAIL the checks threw: " + error + "\n"
    }
    const screen = loader.item as Item
    screen.grabToImage(function (result) {
      // One message, so tests/greeter.sh, which stops the greeter at the
      // first of these lines, sees all of them.
      console.log(failures + "GREETER_SHOT " + (result.saveToFile(shot.out) ? "saved " : "FAILED ") + shot.out)
    })
  }

  Loader {
    id: loader
    width: shot.shotWidth
    height: shot.shotHeight
    source: "Main.qml"
    onStatusChanged: {
      if (status === Loader.Error) {
        console.error("GREETER_FAIL Main.qml did not load")
      }
    }
  }

  // The geometry check runs 300 ms after the last change (LockLayout's
  // geometryPending). A stage ends once the check has run and nothing has
  // changed for two ticks: one tick could fall before a change's debounce
  // has started.
  Timer {
    interval: 50
    repeat: true
    running: loader.status === Loader.Ready && shot.stage !== "done"
    onTriggered: {
      const view = shot.findNamed(loader.item as Item, "greeterView")
      if (!view) {
        console.error("GREETER_FAIL no greeterView")
        shot.stage = "done"
        return
      }
      if (view.geometryPending)
        shot.pendingSeen = true
      if (!(view.width > 0) || view.geometryPending || !shot.pendingSeen || shot.imagesLoading(view)) {
        shot.stillTicks = 0
        return
      }
      shot.stillTicks += 1
      if (shot.stillTicks < 2)
        return
      shot.stillTicks = 0
      if (shot.stage === "start") {
        shot.stage = "state"
        shot.drive(view)
      } else {
        shot.stage = "done"
        grabTimer.start()
      }
    }
  }

  Timer {
    id: grabTimer
    interval: shot.settle
    onTriggered: shot.finish(shot.findNamed(loader.item as Item, "greeterView"))
  }
}
