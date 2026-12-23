import QtQuick
import QtTest
import Quickshell
import Quickshell.Io

ShellRoot {
  id: shell
  property var stock: null
  // A stand-in for Foamy Weather's service (4.5 only): a foamy.weather
  // target in IpcRegistry that answers current() with `reply`, where
  // __UPDATED__ becomes the time `age` seconds ago (ISO 8601).
  property var weatherPeer: null
  property string weatherReply: ""
  property int weatherAge: 0
  property int weatherCalls: 0
  // Stands in for Omarchy's shell: records what saveLook asks it to write.
  QtObject {
    id: fakeShell
    property string module: ""
    property var entry: null
    function updateEntryInline(moduleName, settings) {
      var changed = JSON.stringify(entry) !== JSON.stringify(settings)
      module = moduleName
      entry = settings
      return changed
    }
  }
  Service {
    id: service
    shell: fakeShell
  }
  // Deliver a second lid-open request after the last permitted run exits,
  // before the deferred wake result is checked.
  property int duplicateAfterExits: 0
  Connections {
    target: service.testDisplayCommands
    function onWakeEndingChanged() {
      if (service.testDisplayCommands.wakeEnding && shell.duplicateAfterExits > 0) {
        shell.duplicateAfterExits--
        if (shell.duplicateAfterExits === 0)
          Qt.callLater(service.runRequestedWake)
      }
    }
  }
  // The preview overlay is its own layer-shell window with exclusive
  // keyboard focus; the patched one (a Rectangle) is put into a plain
  // window, so real key events reach its focused item.
  FloatingWindow {
    id: previewHost
    visible: true
    implicitWidth: 800
    implicitHeight: 600
    color: "transparent"
  }
  TestEvent {
    id: keys
  }
  // Ticks at the display watch's interval, so a test can wait out the
  // reads a running watch would make (displayCommands' watchTicks).
  Timer {
    id: watchClock
    property int ticks: 0
    interval: service.displayWatchMs
    repeat: true
    running: true
    onTriggered: ticks++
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
  // The overlay's surface (the patched PanelWindow) and its key item, the
  // one child that asks for focus.
  property var previewSurface: null
  function previewKeyItem() {
    var children = previewSurface.children
    for (var i = 0; i < children.length; i++)
      if (children[i].focus)
        return children[i]
    return null
  }
  Component.onCompleted: {
    previewSurface = find(service, "previewView").parent
    previewSurface.parent = previewHost.contentItem
  }
  function weatherAnswer() {
    weatherCalls++
    return weatherReply.replace("__UPDATED__", new Date(Date.now() - weatherAge * 1000).toISOString())
  }
  IpcHandler {
    target: "test"
    function submit(value: string): string {
      service.submitPassword(value)
      return "ok"
    }
    function refuseBeforePrompt(): string {
      service.testPasswordPam.refuseBeforePrompt = true
      return "ok"
    }
    function rejections(): string {
      return String(shell.find(service, "sessionLockView").rejections)
    }
    function failures(): string {
      return String(service.failedAttempts)
    }
    function savedEntry(): string {
      return JSON.stringify({
        module: fakeShell.module,
        entry: fakeShell.entry
      })
    }
    function fingerprintState(): string {
      return JSON.stringify({
        starts: service.testFingerprintPam.starts,
        generation: service.testFingerprintPam.generation,
        streak: service.fingerprintUnreachedStreak,
        delay: service.testRetry.interval,
        retrying: service.testRetry.running,
        active: service.testFingerprintPam.active,
        probing: service.fingerprintProbeStreak,
        probeRetrying: service.testProbeRetry.running,
        backoff: service.fingerprintRetryBackoffMs,
        due: service.fingerprintRetryDueMs,
        resumeWatching: service.testResume.running,
        resumeGrace: service.fingerprintResumedAtMs > 0,
        probeRunning: service.testFingerprintCheck.running
      })
    }
    // A failed claim, and the fingerprint state it left (one call, so the
    // retry wait that follows has not run down yet).
    function fingerprintFail(): string {
      service.testFingerprintPam.active = false
      service.testFingerprintPam.error(1)
      service.testFingerprintPam.completed(1)
      return fingerprintState()
    }
    function blank(): string {
      service.runBlank()
      return "ok"
    }
    function duplicateAfterThirdWake(): string {
      shell.duplicateAfterExits = 3
      return "ok"
    }
    // runWake, and the fingerprint state right after (a nudge it gave).
    function wake(): string {
      service.runWake()
      return fingerprintState()
    }
    function displayCommands(): string {
      return JSON.stringify({
        wake: service.testWake.running,
        blank: service.testBlank.running,
        blanked: service.displayBlanked,
        phase: service.testDisplayCommands.phase,
        wanted: service.testDisplayCommands.wanted,
        unsettled: service.testDisplayCommands.unsettled,
        wakeResult: service.testDisplayCommands.wakeResult,
        checkingWake: service.testDisplayCommands.checkingWake,
        blankInterval: service.testIdleBlank.interval,
        blankArmed: service.testIdleBlank.running,
        waitingForIdle: service.testIdleBlank.waitingForIdle,
        inputWatched: service.testInputIdle.enabled,
        inputRespectsInhibitors: service.testInputIdle.respectInhibitors,
        displayWatched: service.testDisplayWatch.running,
        displayReads: service.testHyprland.reads,
        watchTicks: watchClock.ticks
      })
    }
    // How the fake compositor answers the display watch's reads: "ok",
    // "none" (no answer) or "garbled" (no DPMS state).
    function hyprlandAnswer(value: string): string {
      service.testHyprland.answer = value
      return "ok"
    }
    // A wake that can't start, from now on (true) or no longer (false).
    function wakeUnstartable(value: bool): string {
      service.testWakeUnstartable = value
      return "ok"
    }
    // The fake compositor's answers held back (true), or given, in order,
    // with those held (false).
    function hyprlandHold(value: bool): string {
      service.testHyprland.holding = value
      return "ok"
    }
    // The fake compositor's second monitor still lit from an earlier answer.
    function hyprlandStale(): string {
      service.testHyprland.staleSecond()
      return "ok"
    }
    // The display watch's own reads `value` ms apart (0: as the lock has
    // them), and one of its reads now.
    function watchInterval(value: int): string {
      service.testDisplayWatch.interval = value > 0 ? value : service.displayWatchMs
      return "ok"
    }
    function watchTick(): string {
      service.testDisplayWatch.triggered()
      return "ok"
    }
    function sleepDuringInput(lidFirst: bool): string {
      service.testIdleBlank.stop()
      service.testIdleBlank.triggered()
      blankGap()
      if (lidFirst)
        service.testLockIpc.wake()
      service.testInputIdle.isIdle = true
      return displayCommands()
    }
    function displayArrival(afterSleep: bool): string {
      if (afterSleep)
        sleepGap()
      service.knownScreenCount = 0
      Quickshell.screensChanged()
      return fingerprintState()
    }
    function inputAfterSleep(): string {
      service.testResume.lastTickMs -= 10000
      service.testInputIdle.isIdle = false
      return fingerprintState()
    }
    // The compositor's input idle state, as the lock's IdleMonitor hears
    // it, and the display commands right after (a wake it starts shows).
    function inputIdle(value: bool): string {
      service.testInputIdle.isIdle = value
      return displayCommands()
    }
    // runBlank, and the display commands as it left them (one call, so the
    // wake it may wait for is still the one that was running).
    function blankNow(): string {
      service.runBlank()
      return displayCommands()
    }
    // The idle countdown as a suspend leaves it: armed long ago.
    function blankGap(): string {
      service.testIdleBlank.armedAt -= 60000
      return "ok"
    }
    function identityRefresh(): string {
      service.refreshUserIdentity()
      return "ok"
    }
    function identity(): string {
      return JSON.stringify({
        name: service.userDisplayName,
        passwd: service.testPasswd.running,
        accounts: service.testAccounts.running
      })
    }
    // No real screen (Quickshell.screens empty) while `value`.
    function noScreens(value: bool): string {
      service.testNoScreens = value
      return "ok"
    }
    // The fingerprint reach bound in ms for the next firing only (a running
    // bound restarts with it); the shell's own bound is back for the claim
    // after it, so the state the firing leaves lasts.
    function fingerprintReach(value: int): string {
      var timer = service.testFingerprintReach
      var previous = timer.interval
      var restore = function () {
        timer.triggered.disconnect(restore)
        timer.interval = previous
      }
      timer.triggered.connect(restore)
      timer.interval = value
      return String(previous)
    }
    // renamePreset with a new name `quickshell ipc` would read as an option.
    function dashedRename(): string {
      return service.testFoamyIpc.renamePreset("a", "--help")
    }
    function posterUnstartable(value: bool): string {
      service.testPosterUnstartable = value
      return "ok"
    }
    function posterState(): string {
      return JSON.stringify({
        running: service.testPoster.running
      })
    }
    function unpause(): string {
      service.resumeFingerprint()
      return "ok"
    }
    // omarchy-system-lid-open's `lock wake` right after a resume, before
    // either timer fires: age both clocks and deliver the wake in one turn.
    function wakeAfterSleep(): string {
      blankGap()
      watchSleepGap()
      service.testResume.lastTickMs -= 10000
      return service.testLockIpc.wake()
    }
    function sleepGap(): string {
      service.testResume.lastTickMs -= 10000
      return "ok"
    }
    // The sleep the display watch's clock sees at the end of its next read.
    function watchSleepGap(): string {
      service.testDisplayWatch.lastSeenMs -= 10000
      return "ok"
    }
    // A resume the display watch ticks for before the resume timer does, in
    // one turn: the sleep both clocks see, the resume timer's tick a whole
    // interval away, the display lit by the resume, and the watch's tick.
    function resumeLitFirst(): string {
      service.testResume.lastTickMs -= 10000
      service.testResume.restart()
      service.testDisplayWatch.lastSeenMs -= 10000
      service.testHyprland.light()
      service.testDisplayWatch.triggered()
      return "ok"
    }
    // A read in flight when the machine sleeps, its answer the first thing
    // after the resume. In one turn: the display lit by the resume, the
    // read, the sleep it spans on the display watch's clock and the resume
    // timer's, and that timer's tick a whole interval away. The answer
    // comes a moment later, before either timer ticks again.
    function resumeReplyFirst(): string {
      service.testHyprland.light()
      service.testDisplayWatch.triggered()
      service.testDisplayWatch.lastSeenMs -= 10000
      service.testResume.lastTickMs -= 10000
      service.testResume.restart()
      return "ok"
    }
    function strandedCheck(): string {
      service.strandedLockResolved = false
      service.checkStrandedLock()
      return "ok"
    }
    function strandedResolved(): string {
      return String(service.strandedLockResolved)
    }
    function staleLock(value: bool): string {
      service.testStaleLocked = value
      return "ok"
    }
    function fingerprintMismatch(): string {
      service.testFingerprintPam.active = false
      service.testFingerprintPam.completed(1)
      return "ok"
    }
    function oldPrompt(): string {
      service.fingerprintAttemptPromptedAtMs -= 3000
      return "ok"
    }
    // refreshBackground, and the wallpaper state as it left it (a probe it
    // started shows as probing).
    function wallpaperRefresh(): string {
      service.refreshBackground()
      return wallpaperState()
    }
    function wallpaperState(): string {
      return JSON.stringify({
        path: service.lockWallpaperPath,
        version: service.backgroundVersion,
        source: service.backgroundPath,
        error: service.wallpaperError,
        probing: service.testWallpaperProbe.running,
        probeQueued: service.backgroundProbePending
      })
    }
    function fingerprintPrompt(): string {
      service.testFingerprintPam.pamMessage()
      return "ok"
    }
    function fingerprintMatch(): string {
      service.testFingerprintPam.active = false
      service.testFingerprintPam.completed(0)
      return "ok"
    }
    function fingerprintProbe(): string {
      service.refreshFingerprintStatus()
      return "ok"
    }
    function resume(): string {
      service.restartFingerprintAfterSleep()
      return "ok"
    }
    function doubleReport(value: bool): string {
      service.testPasswordPam.doubleReport = value
      return "ok"
    }
    function previewState(): string {
      return String(service.previewVisible)
    }
    // A real key, the overlay's parts and a second real key in one call:
    // the hold after a close lasts previewHoldMs, less than an IPC round
    // trip can take on a loaded machine. `first`: the key reached the
    // focused key item and closed the overlay; `second`: during the hold the
    // surface is still up with its key item focused, so the next key is
    // still taken by the overlay, not the window under it.
    function previewKeyTwice(): string {
      var item = shell.previewKeyItem()
      var focused = !!item && item.activeFocus
      var sent = keys.keyClick(Qt.Key_Space, Qt.NoModifier, -1)
      var closed = !service.previewVisible
      var parts = JSON.parse(previewParts())
      var held = !!item && item.activeFocus && shell.previewSurface.visible
      var again = keys.keyClick(Qt.Key_Space, Qt.NoModifier, -1)
      return JSON.stringify({
        first: focused && sent && closed,
        second: held && again,
        closed: closed && !service.previewVisible,
        parts: parts
      })
    }
    // The lock target's hidePreview and the parts right after it, in one call.
    function hidePreviewParts(): string {
      service.testLockIpc.hidePreview()
      return previewParts()
    }
    // The overlay's parts: the banner, the hint, the keyboard hold.
    // foamy.lock's JSON calls with arguments just over and at 64 KiB.
    function bigArguments(): string {
      var ipc = service.testFoamyIpc
      function pad(head, bytes) {
        return head + " ".repeat(bytes - head.length)
      }
      var look = '{"preset":"zen"}'
      return JSON.stringify({
        previewLook: {
          over: ipc.previewLook(pad(look, 65537)),
          at: ipc.previewLook(pad(look, 65536))
        },
        saveLook: {
          over: ipc.saveLook(pad(look, 65537)),
          at: ipc.saveLook(pad('{"preset":"zen","bogus":1}', 65536))
        },
        savePreset: {
          over: ipc.savePreset(pad(look, 65537)),
          at: ipc.savePreset(pad('{"id":"big"}', 65536))
        }
      })
    }
    function previewParts(): string {
      var find = shell.find
      var banner = find(shell.previewSurface, "previewBanner")
      var view = find(shell.previewSurface, "previewView")
      var title = banner ? find(banner, "previewBannerTitle") : null
      var hint = banner ? find(banner, "previewBannerHint") : null
      // Drawn, not only set (the banner once laid out at zero width and drew
      // an empty box): the title whole on its line, the hint with room.
      function drawn(text) {
        return !!text && text.text !== "" && text.width > 0 && text.paintedWidth > 0 && text.paintedHeight > 0 && !text.truncated && text.opacity > 0
      }
      return JSON.stringify({
        visible: service.previewVisible,
        holding: service.previewHolding,
        banner: !!banner && banner.visible,
        title: title ? title.text : "",
        hint: hint ? hint.text : "",
        plain: !!title && title.textFormat === Text.PlainText && hint.textFormat === Text.PlainText,
        drawn: drawn(title) && drawn(hint) && title.width >= Math.ceil(title.implicitWidth) - 1 && banner.width >= title.width && banner.height > title.height + hint.height,
        size: banner ? [banner.width, banner.height, title.width, title.implicitWidth, title.paintedWidth] : [],
        view: !!view && view.visible,
        unlockHint: view ? view.showUnlockHint : null
      })
    }
    // 4.5 only: what the omarchy-shell socket would answer, with a second
    // "lock" handler (standing in for omarchy.lock) registered ahead of foamy.
    function registry() {
      var probe = Qt.createQmlObject('import QtQuick; import qs.Commons; QtObject { function registry() { return IpcRegistry } }', service, "RegistryProbe")
      var found = probe.registry()
      probe.destroy()
      return found
    }
    function registryDirect(): string {
      var found = registry()
      return JSON.stringify({
        direct: found.call("lock", "status", []),
        refused: found.call("lock", "destroy", []),
        lockFunctions: found.declaredFunctions(found.handlerFor("lock")).sort(),
        foamyFunctions: found.declaredFunctions(found.handlerFor("foamy.lock")).sort()
      })
    }
    // Put the stand-in ahead of foamy without telling foamy, as if another
    // service (or a later prefer()) had promoted itself.
    function registryShadow(): string {
      var found = registry()
      shell.stock = Qt.createQmlObject('import qs.Commons; ShellIpc { target: "lock"; function status(): string { return "stock" } function lock(): string { return "stock" } function isLocked(): string { return "stock" } }', service, "StockLock")
      found.unregister(shell.stock)
      found.handlers.unshift(shell.stock)
      // 4.6: a ShellIpc enables itself only while it leads its target, and
      // checks that again when the registry's revision changes.
      if (typeof found.touch === "function")
        found.touch()
      return String(found.handlerFor("lock") === shell.stock)
    }
    function registryRoute(): string {
      var found = registry()
      return JSON.stringify({
        first: found.handlerFor("lock") !== shell.stock,
        status: found.call("lock", "status", []),
        isLocked: found.call("lock", "isLocked", []),
        lock: found.call("lock", "lock", [])
      })
    }
    // "none" removes the target; current false stands in for an older
    // Foamy Weather (the target without current()).
    function weatherPeer(reply: string, age: string, current: bool): string {
      shell.weatherReply = reply
      shell.weatherAge = Number(age)
      shell.weatherCalls = 0
      var kind = reply === "none" ? "" : current ? "current" : "older"
      if (shell.weatherPeer && shell.weatherPeer.kind === kind)
        return "ok"
      if (shell.weatherPeer) {
        registry().unregister(shell.weatherPeer)
        shell.weatherPeer.destroy()
        shell.weatherPeer = null
      }
      if (!kind)
        return "ok"
      var body = current ? 'function current(): string { return shell.weatherAnswer() }' : 'function forecast(): string { return "{}" }'
      shell.weatherPeer = Qt.createQmlObject('import qs.Commons; ShellIpc { target: "foamy.weather"; readonly property string kind: "' + kind + '"; ' + body + ' }', shell, "WeatherPeer")
      return "ok"
    }
    function weather(): string {
      return JSON.stringify({
        calls: shell.weatherCalls,
        state: service.weatherState,
        polls: service.weatherPolls,
        pendingLeft: service.weatherPendingLeft,
        retrying: service.testWeatherRetry.running,
        wanted: service.weatherWanted,
        report: service.weatherReport,
        shown: service.weather
      })
    }
    function registryCleanup(): string {
      var found = registry()
      found.unregister(shell.stock)
      shell.stock.destroy()
      shell.stock = null
      service.checkLockRoute()
      return "ok"
    }
  }
}
