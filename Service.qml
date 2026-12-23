pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pam
import Quickshell.Services.Mpris
import Quickshell.Wayland
// Read only: the monitors' native size for a video background.
import Quickshell.Hyprland
// Qualify the theme singleton to avoid QtQuick.Color taking precedence.
import qs.Commons as Commons
import "kit"
import "kit/FoamyIpcResolver.js" as IpcResolver
import "kit/FoamyNative.js" as FoamyNative
import "Model.js" as Model
// Fingerprint recovery adapted from Omarchy PR #7158 and v4.5.0-rc1 (03ff1ef).
import "FingerprintModel.js" as FingerprintModel
import "Layout.js" as Layout
import "elements" as Elements

Item {
  id: root

  property var shell: null
  property string omarchyPath: ""

  readonly property string home: Quickshell.env("HOME")
  // Omarchy owns this path; follow its wallpaper location even with XDG overrides.
  readonly property string stateHome: home + "/.local/state"
  readonly property string userName: Quickshell.env("USER") || Quickshell.env("LOGNAME")
  readonly property string currentBackgroundLink: stateHome + "/omarchy/current/background"

  property bool lockRequested: false
  property bool pendingSessionLock: false
  property bool authenticatingPassword: false
  property bool fingerprintAuthenticating: false
  property bool passwordPamConfigured: false
  property bool fingerprintConfigured: false
  property int fingerprintUnreachedStreak: 0
  property bool fingerprintAttemptReachedDevice: false
  property bool fingerprintAttemptFastError: false
  property double fingerprintAttemptPromptedAtMs: 0
  // Blanking pauses new attempts, preserving a pending backoff until wake.
  property bool fingerprintPaused: false
  property bool fingerprintSleptWhilePaused: false
  // Set by runBlank, cleared by runWake: drawn backgrounds hold still while
  // the display is off (input or a new lock wakes it through runWake).
  property bool displayBlanked: false
  property double fingerprintRetryDueMs: 0
  property int fingerprintRetryBackoffMs: 0
  property int knownScreenCount: 0
  property double fingerprintLastNudgeMs: 0
  property double fingerprintLastSettleMs: 0
  property double fingerprintResumedAtMs: 0
  property int fingerprintProbeStreak: 0
  property bool previewVisible: false
  // For previewHoldMs after the preview overlay closes, its window stays
  // mapped, empty and input-transparent but holding the keyboard: keys
  // typed into the overlay (a password, perhaps, as on a real lock) don't
  // spill into the window below. A real lock ends it at once.
  property bool previewHolding: false
  readonly property int previewHoldMs: 500
  property string enteredPassword: ""
  property string pendingPassword: ""
  property string failureMessage: ""
  property int failedAttempts: 0
  signal passwordRejected
  property string backgroundPath: ""
  property int backgroundVersion: 0
  property string backgroundSignature: ""
  property string videoPosterPath: ""
  property string wallpaperError: ""
  property bool backgroundProbePending: false
  // No helper binary for this CPU (exit 126/127): the plain themed background
  // stays, wallpaperError is helper-unavailable and the probe is not run again.
  property bool wallpaperHelperUnavailable: false
  readonly property bool videoBackground: Commons.Util.isVideoPath(backgroundPath)
  readonly property string lockWallpaperPath: videoBackground ? videoPosterPath : backgroundPath
  readonly property string lockWallpaperUrl: Model.fileUrl(lockWallpaperPath, backgroundVersion)
  property string userDisplayName: ""
  property string userAvatarPath: ""
  property string userAvatarRenderPath: ""
  property int userAvatarVersion: 0
  property bool avatarThumbnailPending: false
  // No helper binary for this CPU (exit 126/127): the initial is shown and
  // the helper is not started again.
  property bool avatarHelperUnavailable: false
  property string lastEvent: "init"
  property string lastEventAt: ""
  property bool strandedLock: false
  property bool strandedLockResolved: false
  // PAM can refuse before prompting or report the same failure twice.
  enum PasswordAttempt {
    Closed,
    WaitingForPrompt,
    Answered
  }
  property int passwordAttempt: Service.Closed
  property string avatarError: ""
  // null until shell.json has been read once.
  property var stockLockEnabled: null
  property string conflictLogged: ""
  // The look (Layout.js): validated apart from `settings`, so a mistake in
  // one never resets the other. The last valid look stays (foamy on start).
  property var look: Layout.defaults()
  // The foamy.lock entry as last read, so saveLook can keep its other keys.
  property var lastEntry: null
  property string lookError: ""
  // The preview overlay's own look (previewPreset); null shows `look`.
  property var previewLook: null
  // User presets (Layout.parseUserPresets): a third group, read item by
  // item from the same entry, never touching `settings` or `look`.
  property var userPresets: []
  property int userPresetsInvalid: 0
  property string userPresetsError: ""
  // The saved look's link to one of them ("" without one, or for an id
  // that isn't in the list).
  property string userPresetLink: ""
  // Whether Omarchy would write shell.json as last read: "ok", "no-entry"
  // (no single foamy.lock entry), or "unreadable" (not a version 1 object,
  // or not read at all), where Omarchy skips the write (persistShellConfig).
  property string entryState: "unreadable"
  // The weather element's data: Foamy Weather's `current()` over
  // FoamyPeerIpc (see pollWeather), checked by Model.parseWeather. Fetched
  // only while a lock or preview shows a look with the weather in it: when
  // it opens, then every weatherPollMs while the display is awake. Shown
  // while under three hours old; hidden on no answer, an error or an
  // invalid reply. weatherState is the last answer's state, or "absent"
  // (no foamy.weather target: nothing is called) or "idle".
  property var weatherReport: null
  property string weatherState: "idle"
  property double weatherClockMs: Date.now()
  property double weatherPolledAtMs: 0
  property int weatherPolls: 0
  property int weatherPendingLeft: 0
  property bool weatherBusy: false
  readonly property int weatherPollMs: 900000
  // A cold service answers "pending" for a few seconds: ask again, at most
  // this many times, this far apart.
  readonly property int weatherRetryMs: 10000
  readonly property int weatherRetries: 3
  readonly property var weather: Model.weatherFresh(weatherReport, weatherClockMs) ? weatherReport : null
  readonly property bool weatherWanted: (lockRequested && !displayBlanked && lookShowsWeather(look)) || (previewVisible && lookShowsWeather(previewLook || look))
  // Lock surfaces that have keyboard focus: the field shows there, or on
  // every surface while none does (Layout.isPrimary).
  property int activeSurfaces: 0
  // The last geometry fallback a lock view reported ("" when none).
  property string layoutError: ""
  property string fallbackPreset: ""
  // The look's own picture, prepared by the helper's sandbox while unlocked
  // (decoded, cropped to the largest screen, blurred). Qt never decodes the
  // original; without a prepared file the theme colour shows.
  readonly property bool pictureWanted: look.background.source === "picture" && look.background.path !== "" && !Layout.isVideoPath(look.background.path)
  // One prepared picture at a time, for the look on screen: the preview's,
  // else the saved one. A view uses it only when it was made for its look.
  readonly property var pictureLook: previewLook || look
  readonly property string lookPictureKey: pictureKey(look)
  readonly property string previewPictureKey: pictureKey(pictureLook)
  property string pictureRenderPath: ""
  property string pictureError: ""
  property string pictureRequestKey: ""
  property bool picturePending: false
  property bool pictureHelperUnavailable: false
  // A video background (Layout.isVideoPath; see videoKey): the helper's
  // video-probe, run in its sandbox while unlocked for the look on screen,
  // gives the poster (the still of a picture source with a video path) and
  // the clip Lock Studio converted for this file and the largest screen's
  // native size, if there is one. The lock never converts and never
  // decodes the original; a view plays only that clip (motion "play").
  readonly property string videoCacheDirectory: avatarCacheDirectory + "/video/"
  // video-probe for a video Omarchy wallpaper's still (posterProc).
  readonly property var posterProbeCommand: FoamyNative.command(FoamyNative.localPath(Qt.resolvedUrl(".")), "foamy-lock-helper", ["video-probe"])
  readonly property bool hyprlandSession: !!Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE")
  // Hyprland's monitors (read only): Qt only knows the integer scale.
  readonly property var videoNatives: {
    var out = []
    var monitors = hyprlandSession ? Hyprland.monitors.values : []
    for (var i = 0; i < monitors.length; i++) {
      var ipc = monitors[i].lastIpcObject
      if (ipc)
        out.push({
          width: Number(ipc.width) || 0,
          height: Number(ipc.height) || 0,
          transform: Number(ipc.transform) || 0
        })
    }
    return out
  }
  readonly property string lookVideoKey: videoKey(look)
  readonly property string previewVideoKey: videoKey(pictureLook)
  property string videoRequestKey: ""
  property string videoPosterRender: ""
  property string videoClipPath: ""
  property string videoError: ""
  property bool videoPending: false
  property bool videoHelperUnavailable: false
  property string videoFailure: ""
  // The display commands run under a deadline in their own process group
  // (timeout signals all of it), so a step that hangs can't hold back every
  // later wake or blank. A wake lights the display first (a quick hyprctl
  // call), then restores the keyboard backlight, which can wait on a
  // blank's lock for up to that blank's deadline, and checks the clamshell.
  readonly property var wakeDeadline: ["timeout", "--kill-after=1s", "15s"]
  readonly property var blankDeadline: ["timeout", "--kill-after=1s", "10s"]
  // A wake's display check: hyprctl answers in milliseconds.
  readonly property var wakeCheckDeadline: ["timeout", "--kill-after=1s", "2s"]
  // The account and fingerprint probes are finite jobs too: getent can hang
  // on a network NSS, and busctl and fprintd-list wait up to D-Bus's ~25 s
  // per call. A probe cut off reads as no answer (the name and avatar stay;
  // the fingerprint state is unknown and asked again), and later refreshes
  // still run.
  readonly property var identityDeadline: ["timeout", "--kill-after=1s", "5s"]
  readonly property var fingerprintProbeDeadline: ["timeout", "--kill-after=1s", "10s"]
  // The display watch (displayPowerWatch) reads Hyprland's monitor list
  // through Quickshell's in-process IPC (null outside a Hyprland session):
  // every displayWatchMs while the lock has the display blanked, each read
  // answered within displayReadMs or failed. A lock logs only its first
  // failed or unreadable read.
  readonly property var hyprlandIpc: hyprlandSession ? Hyprland : null
  readonly property int displayWatchMs: 5000
  readonly property int displayReadMs: 2000
  property bool displayWatchProblemLogged: false
  // Each monitor's last answer while the watch runs. Quickshell takes an
  // answer into every monitor's lastIpcObject, one monitor after another,
  // and signals each one, also when nothing changed; a read ends once all
  // of them have it.
  readonly property var displayPowerAnswer: {
    var monitors = displayPowerWatch.running ? hyprlandIpc.monitors.values : []
    var answer = []
    for (let i = 0; i < monitors.length; i++)
      answer.push(monitors[i].lastIpcObject)
    return answer
  }
  onDisplayPowerAnswerChanged: if (displayPowerRead.running)
    Qt.callLater(finishDisplayPowerRead)
  // From the lock's own blank until a read sees the display off, or a
  // resume is noted: a display read lit meanwhile is that blank not taking
  // effect (a step cut off at its deadline, a display-off that failed), not
  // one lit from outside. The lock then blanks again, at most blankRetries
  // times per blank (retryBlank), and each lock logs it once.
  property bool blankUnconfirmed: false
  readonly property int blankRetries: 2
  readonly property int wakeRetries: 2
  property int blankRetriesLeft: 0
  property bool blankFailureLogged: false

  readonly property bool locked: lockRequested || sessionLock.locked || sessionLock.secure
  readonly property bool authenticating: authenticatingPassword || fingerprintAuthenticating
  readonly property bool fingerprintUnavailable: FingerprintModel.isUnavailable(fingerprintProbeStreak) || (fingerprintConfigured && (!fingerprintAttemptReachedDevice || fingerprintAttemptFastError) && FingerprintModel.isUnavailable(fingerprintUnreachedStreak))
  readonly property string configPath: home + "/.config/omarchy/shell.json"
  property var settings: Model.defaults()
  property string configError: ""
  readonly property var activePlayer: settings.showMedia ? Model.selectPlayer(Mpris.players.values, settings.showBrowserMedia) : null
  readonly property string avatarCacheDirectory: (Quickshell.env("XDG_CACHE_HOME") || home + "/.cache") + "/omarchy/foamy.lock"
  readonly property string userAvatarCachePath: avatarCacheDirectory + "/avatar.png"

  Artwork {
    id: artwork
    player: root.activePlayer
    // Only the styles with a cover show artwork (Layout.ARTWORK_STYLES): a
    // hidden or one-line player, or a look without the cover
    // (media.artwork false), prepares none.
    allowed: root.settings.showMedia && root.settings.showArtwork && !root.look.elements.media.hidden && Layout.ARTWORK_STYLES.indexOf(root.look.elements.media.style) !== -1 && root.look.elements.media.artwork !== false
    locked: root.locked
    hosts: root.settings.artworkHosts
    fileRoots: root.settings.artworkFileRoots
  }

  function applyConfiguration(text) {
    var result = Model.parseConfig(text)
    configError = result.error
    // A broken preferences file must never disable authentication or reset a lock.
    if (result.valid) {
      settings = result.settings
      stockLockEnabled = result.stockLockEnabled
    } else
      console.warn("foamy.lock: " + configError + "; keeping previous settings")
    noteEntryState(text, result.entry)
    // The look keys are read whenever the file has one foamy.lock entry.
    if (result.entry) {
      applyUserPresets(result.entry)
      lastEntry = result.entry
      var parsed = Layout.parseLook(result.entry)
      lookError = parsed.error
      if (parsed.valid) {
        if (JSON.stringify(parsed.look) !== JSON.stringify(look))
          look = parsed.look
      } else
        console.warn("foamy.lock: " + lookError + "; keeping the previous look")
    }
    // Services may have been added or removed with this edit.
    Qt.callLater(checkLockRoute)
  }

  // --- user presets and writes (Lock Studio round 2, step R2-2) --------------

  // Omarchy writes shell.json only over a version 1 object it could read
  // (persistShellConfig skips the write otherwise, and still reports a
  // change): a save must then say write-failed, never ok. An empty file is
  // written, but it has no entry to merge into.
  function noteEntryState(text, entry) {
    var source = String(text || "")
    var config = null
    try {
      config = JSON.parse(source)
    } catch (error) {
      config = null
    }
    var readable = config !== null && typeof config === "object" && !Array.isArray(config) && config.version === 1
    entryState = readable ? (entry ? "ok" : "no-entry") : source.trim() === "" ? "no-entry" : "unreadable"
  }

  function applyUserPresets(entry) {
    var parsed = Layout.parseUserPresets(entry)
    if (JSON.stringify(parsed.presets) !== JSON.stringify(userPresets))
      userPresets = parsed.presets
    userPresetsInvalid = parsed.invalid
    if (parsed.error !== userPresetsError) {
      userPresetsError = parsed.error
      if (parsed.error)
        console.warn("foamy.lock: " + parsed.invalid + " user preset(s) skipped: " + parsed.error)
    }
    userPresetLink = Layout.userPresetLink(entry, parsed.presets)
  }

  // The entry an IPC write merges into, or the reply when there is none
  // to write.
  function writableEntry() {
    if (!shell || typeof shell.updateEntryInline !== "function")
      return "unsupported"
    if (!lastEntry || entryState === "no-entry")
      return "no-entry"
    if (entryState !== "ok")
      return "write-failed"
    return lastEntry
  }

  // Writes `next` (the entry without its id) through Omarchy's own
  // updateEntryInline and takes it as the entry last read at once, so a
  // second write before the file watch reports this one merges over it,
  // never over the entry before (two quick saves don't revert each other).
  function writeEntry(next) {
    if (!shell.updateEntryInline("foamy.lock", next))
      return "unchanged"
    var written = {
      id: "foamy.lock"
    }
    for (var key in next)
      written[key] = next[key]
    lastEntry = written
    applyUserPresets(written)
    return "ok"
  }

  // The catalog's user presets: each with its look and its built-in
  // preset's thumbnail (user presets have none of their own).
  function catalogUserPresets(dir) {
    return userPresets.map(function (preset) {
      return {
        id: preset.id,
        name: preset.name,
        entry: preset.look,
        look: preset.effective,
        thumbnail: dir + "/previews/presets/" + preset.effective.preset + ".png"
      }
    })
  }

  // The socket answers from the first enabled handler for a target. When a
  // second lock service is loaded anyway, lockRoute (foamy-kit
  // FoamyIpcPreference) keeps `lock`, `isLocked` and `status` on this one,
  // the lock the user enabled, so the request and the pre-suspend status poll
  // always reach the same session lock; status then reports the conflict.
  // It only reorders the registry's list: no other handler is removed,
  // disabled or called.
  function checkLockRoute() {
    lockRoute.recheck()
    var reasons = conflictReasons()
    var key = reasons.join(",")
    if (key && key !== conflictLogged)
      console.warn("foamy.lock: another lock service is loaded (" + key + "); keep omarchy.lock in disabledPlugins")
    conflictLogged = key
  }

  function conflictReasons() {
    var reasons = []
    if (stockLockEnabled === true)
      reasons.push("stock-lock-enabled")
    if (lockRoute.others > 0)
      reasons.push("lock-target-shared")
    return reasons
  }

  onSettingsChanged: {
    if (lockRequested)
      armBlankTimer()
  }

  function currentlyLocked() {
    return lockRequested || sessionLock.locked || sessionLock.secure
  }

  function pauseFingerprint() {
    if (fingerprintPaused)
      return
    fingerprintPaused = true
    fingerprintRetryTimer.stop()
  }

  function resumeFingerprint() {
    if (!fingerprintPaused)
      return
    fingerprintPaused = false
    if (fingerprintSleptWhilePaused) {
      fingerprintSleptWhilePaused = false
      noteFingerprintResumed()
      fingerprintRetryBackoffMs = FingerprintModel.MATCH_RETRY_MS
      fingerprintRetryTimer.interval = FingerprintModel.MATCH_RETRY_MS
    } else {
      fingerprintRetryTimer.interval = Math.max(FingerprintModel.MATCH_RETRY_MS, fingerprintRetryDueMs - Date.now())
    }
    if (lockRequested && fingerprintConfigured && !fingerprintAuthenticating)
      fingerprintRetryTimer.restart()
  }

  function noteSleepRequested() {
    if (!lockRequested || !fingerprintPaused)
      return
    // logind holds a suspend for its inhibitor delay, at most 15 seconds here.
    fingerprintResumeTimer.ticksLeft = 20
    fingerprintResumeTimer.lastTickMs = Date.now()
    fingerprintResumeTimer.restart()
  }

  // A resume seen on the wall clock: at a late tick of fingerprintResumeTimer,
  // or at the end of a display watch read (endDisplayPowerRead). Either can
  // come first, and the resume timer does not run for a sleep asked for
  // while the lock was lit. With the reader paused, the reader starts again,
  // the display gets the resume run-up, and a display lit now is the
  // resume's, not the lock's blank failing. Once per resume: the resume
  // timer ends, and the reader is no longer paused.
  function noteResume() {
    fingerprintResumeTimer.stop()
    if (!lockRequested || !fingerprintPaused)
      return
    fingerprintSleptWhilePaused = true
    blankUnconfirmed = false
    resumeFingerprint()
    armBlankTimer(idleBlankTimer.resumeMs)
  }

  function realScreenCount() {
    var screens = Quickshell.screens || []
    var count = 0

    for (var i = 0; i < screens.length; i++) {
      var screen = screens[i]
      if (screen && screen.name && screen.width > 0 && screen.height > 0)
        count += 1
    }

    return count
  }

  function hasRealScreen() {
    return realScreenCount() > 0
  }

  function queueSessionLock() {
    pendingSessionLock = true
    if (!sessionLockStabilizeTimer.running)
      logEvent("lock-pending: screen-stabilizing")
    sessionLockStabilizeTimer.restart()
    if (!pendingSessionLockTimer.running)
      pendingSessionLockTimer.start()
  }

  function requestSessionLock() {
    if (!lockRequested || sessionLock.locked || sessionLock.secure)
      return
    if (sessionLockStabilizeTimer.running)
      return
    if (!hasRealScreen()) {
      if (!pendingSessionLock || lastEvent !== "lock-pending: no-real-screen")
        logEvent("lock-pending: no-real-screen")
      pendingSessionLock = true
      if (!pendingSessionLockTimer.running)
        pendingSessionLockTimer.start()
      return
    }

    pendingSessionLock = false
    pendingSessionLockTimer.stop()
    sessionLock.locked = true
  }

  // ext-session-lock outlives its client, and a restart carries no lock over, so
  // a startup check must distinguish an orphan from another live locker.
  // Outputs can still be absent, so keep retrying an undetermined answer.
  function checkStrandedLock() {
    if (strandedLockResolved || strandedLockCheckProc.running)
      return

    // A lock this shell took is nobody's orphan.
    if (currentlyLocked()) {
      strandedLockResolved = true
      return
    }

    strandedLockCheckProc.running = true
  }

  function recoverStrandedLock() {
    if (!strandedLock || currentlyLocked() || !passwordPamConfigured)
      return
    strandedLock = false
    logEvent("lock-stranded: recovering")
    beginLock()
  }

  function refreshBackground() {
    // Coalesce theme/lock requests while the filesystem probe is in flight.
    if (wallpaperProbeProc.running) {
      backgroundProbePending = true
      return
    }
    backgroundProbePending = false
    if (wallpaperHelperUnavailable)
      return
    wallpaperProbeProc.running = true
  }

  function refreshPoster() {
    if (!videoBackground) {
      videoPosterPath = ""
      return
    }
    if (posterProc.running)
      return
    var size = Model.videoScreenSize(videoNatives, Quickshell.screens || [])
    posterProc.sourcePath = backgroundPath
    posterProc.request = JSON.stringify({
      path: backgroundPath,
      width: size[0],
      height: size[1]
    })
    posterProc.stdinEnabled = true
    posterProc.sourceSignature = backgroundSignature
    posterProc.running = true
  }

  function refreshFingerprintStatus() {
    if (!fingerprintCheckProc.running)
      fingerprintCheckProc.running = true
  }

  // An unreachable fprintd -- restarting under the resume hook, or still
  // activating -- answers the probe with an error, not with "no prints".
  // Concluding "not configured" from that stopped the retry loop and the
  // sleep watch for the rest of the lock (#9453); keep the current state and
  // ask again instead. Only a definitive answer changes anything.
  function applyFingerprintProbe(text) {
    var status = FingerprintModel.classifyProbe(text)
    if (status === "unknown") {
      if (fingerprintConfigured)
        return
      fingerprintProbeStreak += 1
      if (lockRequested) {
        fingerprintRecheckTimer.interval = FingerprintModel.retryDelayMs(fingerprintProbeStreak)
        fingerprintRecheckTimer.restart()
      }
      return
    }
    fingerprintProbeStreak = 0
    fingerprintRecheckTimer.stop()
    fingerprintConfigured = status === "yes"
    if (lockRequested && fingerprintConfigured) {
      // A pending retry already owns the next attempt.
      if (!fingerprintRetryTimer.running)
        startFingerprint()
    } else if (!fingerprintConfigured) {
      // abort() delivers no completion signal, so close the attempt here
      // too; settle returns before arming a retry while unconfigured.
      if (fingerprintPam.active)
        fingerprintPam.abort()
      settleFingerprintAttempt()
      fingerprintRetryTimer.stop()
    }
  }

  function refreshUserIdentity() {
    if (!userName || passwdIdentityProc.running || accountsIdentityProc.running)
      return
    passwdIdentityProc.running = true
  }

  function refreshAvatarThumbnail() {
    if (!userAvatarPath) {
      userAvatarRenderPath = ""
      userAvatarVersion += 1
      return
    }

    // Identity probes can finish while a previous thumbnail is rendering.
    // Coalesce them into one follow-up so the newest account icon wins.
    if (avatarThumbnailProc.running) {
      avatarThumbnailPending = true
      return
    }
    if (avatarHelperUnavailable) {
      applyAvatarResult('{"ok":false,"error":"helper-unavailable"}')
      return
    }

    // The same sandboxed decoder as media artwork (foamy-lock-helper), bounded by
    // its own alarm and an outer timeout, so a pathological picture can
    // neither run ImageMagick delegates nor hang the refresh.
    avatarThumbnailProc.request = JSON.stringify({
      kind: "avatar",
      path: userAvatarPath
    })
    avatarThumbnailProc.stdinEnabled = true
    avatarThumbnailProc.running = true
  }

  function applyAvatarResult(text) {
    var result = null
    try {
      result = JSON.parse(String(text || ""))
    } catch (error) {
      result = null
    }
    if (result && result.ok === true && result.path === userAvatarCachePath) {
      avatarError = ""
      userAvatarRenderPath = userAvatarCachePath
    } else {
      var code = result && typeof result.error === "string" && /^[a-z-]{1,48}$/.test(result.error) ? result.error : "avatar-helper-failed"
      avatarError = code
      // Without Bubblewrap or ImageMagick there is no thumbnail at all; the
      // user's own picture is then shown as before. A picture the sandbox
      // rejected or timed out on never reaches Qt's decoder: the initial shows.
      userAvatarRenderPath = code === "decoder-unavailable" ? userAvatarPath : ""
    }
    userAvatarVersion += 1
  }

  function applyPasswdIdentity(value) {
    var line = String(value || "").trim().split("\n")[0]
    var fields = line.split(":")
    if (fields.length < 7)
      return
    userDisplayName = String(fields[4] || "").split(",")[0].trim()
    var accountHome = String(fields[5] || "").trim() || home
    userAvatarPath = accountHome + "/.face"
    refreshAvatarThumbnail()
  }

  function applyAccountsIdentity(value) {
    var lines = String(value || "").trim().split("\n")
    if (lines.length < 4)
      return
    var values = []
    try {
      for (var i = 0; i < lines.length; i++)
        values.push(JSON.parse(lines[i]).data)
    } catch (error) {
      return
    }

    var realName = String(values[0] || "").trim()
    var iconFile = String(values[1] || "").trim()
    var accountHome = String(values[3] || "").trim() || home
    if (realName)
      userDisplayName = realName
    userAvatarPath = iconFile || userAvatarPath || accountHome + "/.face"
    refreshAvatarThumbnail()
  }

  onPreviewVisibleChanged: {
    if (previewVisible) {
      previewHolding = false
      previewHoldTimer.stop()
    } else {
      previewLook = null
      previewHolding = true
      previewHoldTimer.restart()
    }
  }
  onPreviewLookChanged: {
    Qt.callLater(refreshPicture)
    refreshVideoScreens()
  }
  // Fallback reports describe the views of the current lock and look.
  onLockRequestedChanged: {
    if (lockRequested)
      clearLayoutFallback()
    else
    // A picture changed while locked is prepared once unlocked.
    {
      refreshPicture()
      refreshVideo()
    }
  }
  onLookChanged: {
    clearLayoutFallback()
    // After the bindings that read the look have caught up.
    Qt.callLater(refreshPicture)
    refreshVideoScreens()
  }
  // The look, the Omarchy wallpaper or a screen changed what to probe.
  onPreviewVideoKeyChanged: Qt.callLater(refreshVideo)

  // The largest screen in logical pixels, inside the helper's bounds.
  function pictureSize() {
    var screens = Quickshell.screens || []
    var width = 0
    var height = 0
    for (var i = 0; i < screens.length; i++) {
      if (!screens[i])
        continue
      width = Math.max(width, Math.round(screens[i].width || 0))
      height = Math.max(height, Math.round(screens[i].height || 0))
    }
    if (width < 16 || height < 16)
      return [1920, 1080]
    return [Math.min(width, 7680), Math.min(height, 4320)]
  }

  // The helper request for a look's picture, "" when it has none.
  function pictureKey(target) {
    var background = target ? target.background : null
    if (!background || background.source !== "picture" || !background.path || Layout.isVideoPath(background.path))
      return ""
    var size = pictureSize()
    return JSON.stringify({
      kind: "background",
      path: background.path,
      width: size[0],
      height: size[1],
      blur: background.blur
    })
  }

  // --- video backgrounds --------------------------------------------------------

  // The video a look shows: a picture source's video path (its poster is
  // the still either way), or the Omarchy wallpaper when it is a video and
  // the look plays (its still stays Omarchy's poster). "" otherwise.
  function videoSourcePath(target) {
    var background = target ? target.background : null
    if (!background)
      return ""
    if (background.source === "picture" && Layout.isVideoPath(background.path))
      return background.path
    if (background.source === "omarchy" && videoBackground && Layout.playsVideo(background))
      return backgroundPath
    return ""
  }

  function isVideoPicture(target) {
    return !!target && target.background.source === "picture" && Layout.isVideoPath(target.background.path)
  }

  // The helper's video-probe request for a look ("" without a video): the
  // file and the largest screen's native size, the clip's key.
  function videoKey(target) {
    var path = videoSourcePath(target)
    if (!path)
      return ""
    var size = Model.videoScreenSize(videoNatives, Quickshell.screens || [])
    return JSON.stringify({
      path: path,
      width: size[0],
      height: size[1]
    })
  }

  // Asks Hyprland for its monitors again (a read-only query), so the native
  // size follows mode and scale changes.
  function refreshVideoScreens() {
    if (hyprlandSession)
      Hyprland.refreshMonitors()
  }

  function refreshVideo() {
    var key = previewVideoKey
    if (!key) {
      videoRequestKey = ""
      videoPosterRender = ""
      videoClipPath = ""
      videoError = ""
      return
    }
    if (key === videoRequestKey)
      return
    // Probed while unlocked only, as the picture is prepared.
    if (currentlyLocked())
      return
    if (videoProc.running) {
      videoPending = true
      return
    }
    // Never the previous video's poster or clip under this key.
    videoRequestKey = key
    videoPosterRender = ""
    videoClipPath = ""
    if (videoHelperUnavailable) {
      applyVideoResult('{"ok":false,"error":"helper-unavailable"}', key)
      return
    }
    videoProc.request = key
    videoProc.stdinEnabled = true
    videoProc.running = true
  }

  // The probe's reply for `request` (Model.videoProbeResult's checks).
  function applyVideoResult(text, request) {
    if (request !== videoRequestKey)
      return
    var result = Model.videoProbeResult(text, videoCacheDirectory)
    var violations = result.ok && Array.isArray(result.reply.violations) ? result.reply.violations : []
    videoPosterRender = result.poster
    videoClipPath = result.clip
    videoError = !result.ok ? result.error : violations.length > 0 && /^[a-z-]{1,48}$/.test(String(violations[0])) ? String(violations[0]) : !result.poster ? "video-poster-missing" : ""
    if (videoError)
      console.warn("foamy.lock: video background has no poster or clip (" + videoError + ")")
  }

  // A view gave up on the clip ("error" or "stall"): its poster stays.
  function noteVideoFailure(reason) {
    videoFailure = reason
    logEvent("video-gave-up: " + reason)
  }

  function refreshPicture() {
    var key = pictureKey(pictureLook)
    if (!key) {
      pictureRequestKey = ""
      pictureRenderPath = ""
      pictureError = ""
      return
    }
    if (key === pictureRequestKey)
      return
    // Prepared while unlocked only: a lock keeps what it was shown with.
    if (currentlyLocked())
      return
    if (pictureProc.running) {
      picturePending = true
      return
    }
    pictureRequestKey = key
    if (pictureHelperUnavailable) {
      applyPictureResult('{"ok":false,"error":"helper-unavailable"}')
      return
    }
    pictureProc.request = key
    pictureProc.stdinEnabled = true
    pictureProc.running = true
  }

  function applyPictureResult(text) {
    var result = null
    try {
      result = JSON.parse(String(text || ""))
    } catch (error) {
      result = null
    }
    var directory = avatarCacheDirectory + "/background/";
    if (result && result.ok === true && typeof result.path === "string" && result.path.indexOf(directory) === 0 && /^[0-9a-f]{64}\.png$/.test(result.path.slice(directory.length))) {
      pictureError = ""
      pictureRenderPath = result.path
    } else {
      pictureError = result && typeof result.error === "string" && /^[a-z-]{1,48}$/.test(result.error) ? result.error : "picture-helper-failed"
      pictureRenderPath = ""
      console.warn("foamy.lock: background picture unavailable (" + pictureError + "); showing the theme colour")
    }
  }

  function clearLayoutFallback() {
    layoutError = ""
    fallbackPreset = ""
  }

  function noteLayoutFallback(error, preset) {
    layoutError = error
    fallbackPreset = preset
    logEvent("layout-fallback: " + error + " -> " + preset)
  }

  function logEvent(event) {
    lastEvent = event
    lastEventAt = new Date().toISOString()
    console.log("foamy.lock " + lastEventAt + " " + event)
  }

  function resetAuthenticationState() {
    enteredPassword = ""
    pendingPassword = ""
    failureMessage = ""
    failedAttempts = 0
    authenticatingPassword = false
    passwordAttempt = Service.Closed
    fingerprintAuthenticating = false
    fingerprintUnreachedStreak = 0
    fingerprintAttemptFastError = false
    fingerprintAttemptPromptedAtMs = 0
    fingerprintLastNudgeMs = 0
    fingerprintLastSettleMs = 0
    fingerprintResumedAtMs = 0
    fingerprintProbeStreak = 0
    fingerprintPaused = false
    fingerprintSleptWhilePaused = false
    fingerprintRecheckTimer.stop()
    fingerprintRetryTimer.stop()
    fingerprintReachTimer.stop()
    fingerprintResumeTimer.stop()
    if (passwordPam.active)
      passwordPam.abort()
    if (fingerprintPam.active)
      fingerprintPam.abort()
  }

  function beginLock() {
    if (!passwordPamConfigured) {
      logEvent("lock-denied: missing-pam")
      return false
    }

    resetAuthenticationState()
    // The preview overlay is not a lock; never leave it behind a real one.
    previewVisible = false
    endPreviewHold()
    lockRequested = true
    displayBlanked = false
    // A wake that gave up before this lock is no failure of this one.
    if (displayCommands.wakeResult === "failed")
      displayCommands.wakeResult = ""
    displayWatchProblemLogged = false
    blankFailureLogged = false
    armBlankTimer()
    logEvent("lock-requested")
    queueSessionLock()
    openWeather()

    Qt.callLater(function () {
      root.refreshBackground()
      root.refreshFingerprintStatus()
      root.refreshUserIdentity()
    })

    return true
  }

  // Whether a look shows the weather element.
  function lookShowsWeather(target) {
    var item = target && target.elements ? target.elements.weather : null
    return !!item && !item.hidden
  }

  // A lock or preview opened: fetch the weather now (when its look shows it).
  function openWeather() {
    weatherPolledAtMs = 0
    Qt.callLater(pollWeatherIfDue)
  }

  function pollWeatherIfDue() {
    if (weatherWanted && Date.now() - weatherPolledAtMs >= weatherPollMs)
      pollWeather()
  }

  function pollWeather() {
    if (!weatherWanted)
      return
    weatherPendingLeft = weatherRetries
    weatherPolledAtMs = Date.now()
    requestWeather()
  }

  // One call. An absent Foamy Weather costs nothing: without a foamy.weather
  // target in IpcRegistry nothing is called and no process starts.
  function requestWeather() {
    weatherRetryTimer.stop()
    if (IpcResolver.handlersFor(root, "foamy.weather").length === 0) {
      weatherState = "absent"
      weatherReport = null
      return
    }
    if (weatherBusy)
      return
    weatherBusy = true
    weatherPolls++
    weatherPeer.call("foamy.weather", "current", [], function (ok, output) {
      root.weatherBusy = false
      root.applyWeatherReply(ok, output)
    })
  }

  // A reply ("Function not found." from an older Foamy Weather is not ok):
  // pending asks again later and keeps what shows; anything else replaces it.
  function applyWeatherReply(ok, output) {
    weatherClockMs = Date.now()
    var parsed = ok ? Model.parseWeather(output, weatherClockMs) : {
      state: "unavailable",
      weather: null
    }
    weatherState = parsed.state
    if (parsed.state === "pending") {
      if (weatherPendingLeft > 0 && weatherWanted) {
        weatherPendingLeft--
        weatherRetryTimer.restart()
      }
      return
    }
    weatherReport = parsed.state === "ok" ? parsed.weather : null
  }

  function finishUnlock() {
    if (!root.currentlyLocked())
      return
    lockRequested = false
    pendingSessionLock = false
    sessionLockStabilizeTimer.stop()
    pendingSessionLockTimer.stop()
    resetAuthenticationState()
    idleBlankTimer.stop()
    sessionLock.locked = false
    logEvent("unlocked")
    // The restore after unlock is a request of its own (requestDisplay).
    runWake(0, true)
  }

  // `runUpMs`: the least time before the display blanks (a resume's
  // idleBlankTimer.resumeMs); blankAfterSec when it is longer.
  function armBlankTimer(runUpMs) {
    idleBlankTimer.waitingForIdle = false
    idleBlankTimer.armedAt = Date.now()
    idleBlankTimer.runUpMs = runUpMs || 0
    if (settings.blankAfterSec === null)
      idleBlankTimer.stop()
    else
      idleBlankTimer.restart()
  }

  function wakeSpannedSleep() {
    var now = Date.now()
    if (displayPowerWatch.running && FingerprintModel.spannedSleep(now - displayPowerWatch.lastSeenMs, displayPowerWatch.interval + displayPowerRead.interval))
      return true
    return fingerprintResumeTimer.running && FingerprintModel.spannedSleep(now - fingerprintResumeTimer.lastTickMs, fingerprintResumeTimer.interval)
  }

  function runWake(runUpMs, fresh) {
    // Input can beat both resume watches. Reset the reader's retry state
    // before clearing the blank, but keep the normal input countdown.
    if (fingerprintPaused && wakeSpannedSleep())
      noteResume()
    displayBlanked = false
    requestDisplay("wake", fresh)
    if (lockRequested)
      armBlankTimer(runUpMs)
    resumeFingerprint()
    nudgeFingerprint()
  }

  // Neither lid-open nor an arriving display proves input. Preserve the
  // resume delay even when the blank countdown is the only clock left.
  function passiveWakeRunUp() {
    if (wakeSpannedSleep())
      return idleBlankTimer.resumeMs
    if (!idleBlankTimer.running)
      return 0
    return idleBlankTimer.spannedSleep() ? idleBlankTimer.resumeMs : idleBlankTimer.runUpMs
  }

  function runRequestedWake() {
    logEvent("wake: requested")
    runWake(passiveWakeRunUp())
  }

  // A keypress, touch, or cursor move is the user saying the reader is worth
  // trying now, so collapse a backed-off wait to a prompt retry rather than
  // ride out the cap. Rate-limited (see shouldNudge): a moving cursor raises a
  // wake per motion event, and without the floor each fresh backoff wait would
  // be re-collapsed straight back into the storm the backoff exists to prevent;
  // past the floor, the current tier paces repeat nudges.
  function nudgeFingerprint() {
    if (!lockRequested)
      return
    if (!fingerprintConfigured && fingerprintRecheckTimer.running) {
      var now = Date.now()
      if (FingerprintModel.shouldNudge(now, fingerprintLastNudgeMs, now - FingerprintModel.IDLE_CLEAR_MS, fingerprintRecheckTimer.interval)) {
        fingerprintLastNudgeMs = now
        fingerprintRecheckTimer.interval = FingerprintModel.MATCH_RETRY_MS
        fingerprintRecheckTimer.restart()
      }
      return
    }
    if (!fingerprintConfigured)
      return
    if (fingerprintPam.active || fingerprintAuthenticating)
      return
    if (!fingerprintRetryTimer.running)
      return
    var now = Date.now()
    if (!FingerprintModel.shouldNudge(now, fingerprintLastNudgeMs, fingerprintLastSettleMs, fingerprintRetryBackoffMs))
      return
    fingerprintLastNudgeMs = now
    armFingerprintRetry(FingerprintModel.MATCH_RETRY_MS)
  }

  function armFingerprintRetry(delayMs) {
    fingerprintRetryTimer.interval = delayMs
    fingerprintRetryBackoffMs = delayMs
    fingerprintRetryDueMs = Date.now() + delayMs
    if (!fingerprintPaused)
      fingerprintRetryTimer.restart()
  }

  // Monotonic timers pause across suspend, so a wait armed before the sleep
  // picks up mid-count afterwards -- and the streak it was pacing was built
  // against the reader as it stood before the sleep. The resume hook is
  // restarting fprintd, so that streak is stale: drop it, and open the grace
  // window in which the restart landing under an attempt does not count as a
  // miss either (see RESUME_GRACE_MS). Idempotent within the window, since a
  // resume can be noticed by more than one timer.
  function noteFingerprintResumed() {
    var now = Date.now()
    if (FingerprintModel.inResumeGrace(now, fingerprintResumedAtMs))
      return
    logEvent("fingerprint-resume: streak=" + fingerprintUnreachedStreak)
    fingerprintResumedAtMs = now
    fingerprintUnreachedStreak = 0
  }

  // A resume noticed while a backed-off wait is pending: retry the fresh
  // reader now, instead of after the remaining wait or the next keypress.
  // An attempt still in flight is worse than a pending wait: the hook has
  // restarted fprintd under it, so it sits on a dead conversation that
  // pam_fprintd takes ~25s to give up on (#8747) while the icon invites
  // touches that cannot work. Abort it and settle -- inside the grace
  // window, so the kill never counts toward the notice -- and the settle
  // arms the fast retry itself.
  function restartFingerprintAfterSleep() {
    noteFingerprintResumed()
    if (fingerprintAuthenticating || fingerprintPam.active) {
      if (fingerprintPam.active)
        fingerprintPam.abort()
      settleFingerprintAttempt()
      return
    }
    if (!fingerprintRetryTimer.running)
      return
    armFingerprintRetry(FingerprintModel.MATCH_RETRY_MS)
  }

  function runBlank() {
    displayBlanked = true
    blankUnconfirmed = true
    blankRetriesLeft = blankRetries
    pauseFingerprint()
    requestDisplay("blank")
  }

  // Every wake and blank goes through here; displayCommands owns what runs.
  // A wake starts at once, also beside a blank still running (the display
  // lights without waiting up to that blank's deadline); that overlap leaves
  // the display unknown, since either one's steps can land last. A blank
  // never starts beside another command: a wake's keyboard restore, or an
  // overlapped blank's display off, could land after it. A request that the
  // command running already carries out is dropped. Whatever is left (an
  // overlap, a blank behind a wake) runs once, as the latest request, when
  // the last command ends (displayCommandEnded).
  //
  // A wake request owns up to wakeRetries more tries (wakeEnded). One made
  // while a wake runs, runs again or is checked joins it and keeps its tries
  // left, so repeated requests never add runs. A `fresh` one (the restore
  // after unlock) is a new owner with its own tries: an earlier wake's check
  // or retry no longer counts, and a wake still running (an earlier one)
  // ends first; then this one runs (displayCommandEnded).
  function requestDisplay(intent, fresh) {
    displayCommands.wanted = intent
    if (intent === "wake") {
      // The same request also owns the gap after exit and the wait for an
      // overlapping blank. A wake can still overtake a queued blank.
      if (!fresh && (displayCommands.wakeResult === "pending" || displayCommands.wakeResult === "retrying"))
        return
      if (!fresh && wakeProcess.running) {
        displayCommands.wakeResult = "pending"
        return
      }
      stopWakeCheck()
      displayCommands.wakeRequest++
      displayCommands.wakeRetriesLeft = wakeRetries
      displayCommands.wakeResult = "pending"
      if (!wakeProcess.running)
        startDisplayCommand("wake")
      return
    }
    displayCommands.wakeResult = ""
    stopWakeCheck()
    if (!wakeProcess.running && !blankProcess.running)
      startDisplayCommand("blank")
  }

  function startDisplayCommand(intent) {
    // A command that starts makes a wake's display check moot.
    stopWakeCheck()
    // Only a wake starts beside another command: a blank still running.
    displayCommands.overlapped = intent === "wake" && blankProcess.running
    displayCommands.started = intent
    if (intent === "wake") {
      displayCommands.wakeExitCode = -1
      displayCommands.startedWakeRequest = displayCommands.wakeRequest
      wakeProcess.running = true
    } else {
      blankProcess.running = true
    }
  }

  // A display command's end (also when it couldn't start). Once none runs,
  // the latest request runs again if what ran may not have left the display
  // that way. True when it started one.
  function displayCommandEnded() {
    if (wakeProcess.running || blankProcess.running || !displayCommands.unsettled)
      return false
    startDisplayCommand(displayCommands.wanted)
    return true
  }

  // blankProcess's end. Unless a command runs again, a display still
  // blanked is read at once: off confirms the blank, and lit means that it
  // did not take effect (finishDisplayPowerRead), so a display lit later is
  // lit from outside.
  function blankFinished() {
    displayCommands.blankEnding = false
    if (displayCommandEnded())
      return
    if (displayPowerWatch.running)
      readDisplayPower()
  }

  // wakeProcess's end. omarchy-system-wake runs display on, keyboard restore
  // and the clamshell check and ignores their statuses, so its exit says
  // only whether it ran through: no exit (it couldn't start) or 126/127 is
  // a launch failure, 124/137 its deadline (a step it never reached, such
  // as the keyboard restore after display on). Such a failure stands
  // whatever the display shows. Once no command runs and this wake's
  // request is still the latest, a Hyprland session checks the display once
  // (checkWake): a monitor in use still off is a failure too. Monitors
  // that are disabled (a closed lid in clamshell mode) don't count. Without
  // Hyprland the exit decides. A failed wake runs again, at most
  // wakeRetries times per request; then the lock logs it and stops until
  // the next request.
  function wakeEnded() {
    displayCommands.wakeEnding = false
    var code = displayCommands.wakeExitCode
    var failure = code === -1 || code === 126 || code === 127 ? "launch-failed" : code === 124 || code === 137 ? "timed-out" : code !== 0 ? "exit-" + code : ""
    // A command that runs again (an overlap, a blank behind this wake, a
    // newer wake request) or one still running decides instead.
    if (displayCommandEnded() || wakeProcess.running || blankProcess.running || displayCommands.wanted !== "wake")
      return
    if (hyprlandIpc === null) {
      settleWake(failure)
      return
    }
    displayCommands.wakeFailure = failure
    displayCommands.checkingWake = true
    displayCommands.checkGeneration++
    // A check process still ending (one that was stopped) is waited for.
    if (!wakeCheckProc.running)
      runWakeCheck()
  }

  // The wake check is its own query (wakeCheckProc), apart from the display
  // watch's reads, so only its own answer settles it: each run carries the
  // check it belongs to.
  function runWakeCheck() {
    wakeCheckProc.generation = displayCommands.checkGeneration
    wakeCheckProc.succeeded = false
    wakeCheckProc.running = true
  }

  // wakeCheckProc's end, answered or not (no answer, a failed hyprctl, its
  // deadline: the display is unknown).
  function wakeCheckEnded() {
    displayCommands.checkEnding = false
    if (!displayCommands.checkingWake || wakeCheckProc.running)
      return
    if (wakeCheckProc.generation !== displayCommands.checkGeneration) {
      runWakeCheck()
      return
    }
    var monitors = null
    try {
      if (wakeCheckProc.succeeded)
        monitors = JSON.parse(wakeCheckOutput.text)
    } catch (error) {
      monitors = null
    }
    finishWakeCheck(Model.displayAwake(monitors))
  }

  // power: "lit", "dark" or "unknown" (Model.displayAwake).
  function finishWakeCheck(power) {
    var failure = displayCommands.wakeFailure
    stopWakeCheck()
    if (displayCommands.wanted !== "wake")
      return
    settleWake(failure !== "" ? failure : power === "dark" ? "display-off" : "")
  }

  function stopWakeCheck() {
    if (!displayCommands.checkingWake)
      return
    displayCommands.checkingWake = false
    displayCommands.wakeFailure = ""
    displayCommands.checkGeneration++
    if (wakeCheckProc.running)
      wakeCheckProc.running = false
  }

  function settleWake(failure) {
    if (failure === "") {
      displayCommands.wakeResult = "ok"
      return
    }
    if (displayCommands.wakeRetriesLeft > 0) {
      displayCommands.wakeRetriesLeft--
      displayCommands.wakeResult = "retrying"
      logEvent("wake: " + failure + ", trying again")
      startDisplayCommand("wake")
      return
    }
    displayCommands.wakeResult = "failed"
    logEvent("wake: " + failure + ", giving up until the next wake")
  }

  // One display watch read, at a tick or at the end of the lock's own blank.
  // Hyprland's answer ends it (finishDisplayPowerRead), or its deadline.
  function readDisplayPower() {
    displayPowerRead.restart()
    hyprlandIpc.refreshMonitors()
  }

  // The end of a display watch read, by its answer or its deadline: the one
  // place where the watch looks at the wall clock. Timers and a read in
  // flight all stand still through a suspend, so the first read to end after
  // a resume sees the clock jump since the watch started or since its last
  // read ended, whichever of the answer, the watch's tick and the resume
  // tick comes first, and the resume is noted before the result is used.
  function endDisplayPowerRead() {
    displayPowerRead.stop()
    var now = Date.now()
    if (FingerprintModel.spannedSleep(now - displayPowerWatch.lastSeenMs, displayPowerWatch.interval + displayPowerRead.interval))
      noteResume()
    displayPowerWatch.lastSeenMs = now
  }

  // Hyprland's answer to a display watch read (once per answer: a read that
  // ended, or that the watch dropped, takes no later one). A display lit from
  // outside is a full wake, as input is: the lit lock screen asks for a
  // finger, so the reader listens again, and the countdown blanks the
  // display again. Unlike input, it is no sign of the user, so a run-up
  // already armed (a resume's) stays: a resumed panel can light seconds
  // after the lock sees it on. A display still lit from the lock's own
  // blank is that blank failing (retryBlank).
  function finishDisplayPowerRead() {
    if (!displayPowerRead.running)
      return
    endDisplayPowerRead()
    var power = Model.displayPower(displayPowerAnswer)
    if (power === "unknown") {
      noteDisplayWatchProblem("unreadable")
      return
    }
    if (power === "off") {
      blankUnconfirmed = false
      return
    }
    if (blankUnconfirmed) {
      retryBlank()
      return
    }
    logEvent("wake: display lit while blanked")
    runWake(idleBlankTimer.running ? idleBlankTimer.runUpMs : 0)
  }

  // A failed or unreadable read changes nothing; the watch reads again.
  function noteDisplayWatchProblem(problem) {
    if (displayWatchProblemLogged)
      return
    displayWatchProblemLogged = true
    logEvent("display-watch: " + problem)
  }

  // The lock's own blank left the display on. Running the blank again
  // twice covers a step that failed for a moment, such as a busy keyboard
  // backlight cut off at the deadline; a blank that fails three times in a
  // row fails again, and each try is a blank process of up to 10 s. After
  // that the display stays on until input. The watch
  // reads only while neither the blank nor the wake runs.
  function retryBlank() {
    if (!blankFailureLogged) {
      blankFailureLogged = true
      logEvent("blank: display still lit after the lock's blank")
    }
    if (blankRetriesLeft <= 0)
      return
    blankRetriesLeft--
    requestDisplay("blank")
  }

  function submitPassword(value) {
    var password = String(value || "")
    if (!lockRequested || authenticatingPassword || password.length === 0)
      return
    runWake()
    pendingPassword = password
    failureMessage = ""
    authenticatingPassword = true
    passwordAttempt = Service.WaitingForPrompt

    if (!passwordPam.start()) {
      handlePasswordFailure(false)
      return
    }

    Qt.callLater(respondToPasswordPrompt)
  }

  function respondToPasswordPrompt() {
    if (!authenticatingPassword || !passwordPam.active || !passwordPam.responseRequired)
      return
    passwordAttempt = Service.Answered
    passwordPam.respond(pendingPassword)
  }

  function handlePasswordFailure(rejected) {
    // Settle each attempt once: onError and onCompleted may both report it.
    if (passwordAttempt === Service.Closed)
      return
    var rejectedPassword = rejected && passwordAttempt === Service.Answered
    passwordAttempt = Service.Closed
    if (!lockRequested)
      return
    authenticatingPassword = false
    enteredPassword = ""
    pendingPassword = ""
    failedAttempts += 1
    failureMessage = "Authentication failed (" + failedAttempts + ")"
    if (rejectedPassword)
      passwordRejected()
    runWake()
  }

  function startFingerprint() {
    if (!lockRequested || !sessionLock.secure || !fingerprintConfigured || fingerprintPaused)
      return
    if (fingerprintPam.active || fingerprintAuthenticating)
      return
    fingerprintAuthenticating = true
    fingerprintAttemptReachedDevice = false
    fingerprintAttemptFastError = false
    fingerprintAttemptPromptedAtMs = 0
    if (!fingerprintPam.start()) {
      // Pace a failed start while checking whether its PAM configuration was
      // removed; a definitive "no" stops retries and hides the indicator.
      settleFingerprintAttempt()
      refreshFingerprintStatus()
      return
    }
    // Bound claims that never prompt; a normal verify waits for a finger
    // under pam_fprintd's own timeout after reaching the reader.
    fingerprintReachTimer.restart()
  }

  // A verify prompt is the only PAM message pam_fprintd relays, and only once
  // the claim has landed, so any non-error message means this attempt reached
  // the reader. Immediate device errors still back off. It may now
  // wait for a finger as long as pam_fprintd allows, so the reach bound stops.
  function noteFingerprintReachedDevice() {
    if (fingerprintAttemptReachedDevice)
      return
    fingerprintAttemptReachedDevice = true
    fingerprintAttemptPromptedAtMs = Date.now()
    fingerprintReachTimer.stop()
  }

  // An attempt that never reached the reader within the bound is stuck rather
  // than waiting for a finger — abort it so it settles as unreached, which
  // advances the streak (and so the notice) and retries against a daemon that
  // may now be fresh, instead of hanging silently behind a normal icon.
  function timeoutFingerprintReach() {
    logEvent("fingerprint-reach-timeout")
    if (fingerprintPam.active)
      fingerprintPam.abort()
    settleFingerprintAttempt()
  }

  // One PAM attempt can raise both onError and onCompleted, so fold each
  // attempt into the streak exactly once: fingerprintAuthenticating is the
  // attempt being open, and the first settle closes it. Reached attempts clear
  // the streak; unreached ones advance it and stretch the next retry.
  function settleFingerprintAttempt(deviceError) {
    if (!fingerprintAuthenticating)
      return
    fingerprintAuthenticating = false
    fingerprintReachTimer.stop()
    if (!lockRequested || !fingerprintConfigured)
      return

    // An error can arrive before the sleep watcher notices the wall-clock gap.
    var now = Date.now()
    fingerprintAttemptFastError = !!deviceError && fingerprintAttemptReachedDevice && now - fingerprintAttemptPromptedAtMs < FingerprintModel.FAST_ERROR_MS
    var usableAttempt = fingerprintAttemptReachedDevice && !fingerprintAttemptFastError
    if (!usableAttempt && fingerprintSleepWatch.running && FingerprintModel.spannedSleep(now - fingerprintSleepWatch.lastTickMs, fingerprintSleepWatch.interval)) {
      noteFingerprintResumed()
    }

    // Reached attempts are the steady state (one per swipe window), so only
    // the misses and the recovery from them leave a trace.
    var previousStreak = fingerprintUnreachedStreak
    var inGrace = FingerprintModel.inResumeGrace(now, fingerprintResumedAtMs)
    fingerprintUnreachedStreak = FingerprintModel.nextStreak(previousStreak, usableAttempt, inGrace)
    if (!usableAttempt) {
      var crossed = !FingerprintModel.isUnavailable(previousStreak) && FingerprintModel.isUnavailable(fingerprintUnreachedStreak)
      logEvent((crossed ? "fingerprint-unavailable" : "fingerprint-unreached") + ": streak=" + fingerprintUnreachedStreak)
    } else if (previousStreak > 0) {
      logEvent("fingerprint-recovered: streak=" + previousStreak)
    }
    fingerprintLastSettleMs = now
    armFingerprintRetry(FingerprintModel.retryDelayMs(fingerprintUnreachedStreak))
  }

  function handleFingerprintFinished(result) {
    if (result === PamResult.Success && lockRequested) {
      // A match after a run of misses is the recovery too; the unlock resets
      // the streak without settling, so log it here or it leaves no trace.
      if (fingerprintUnreachedStreak > 0)
        logEvent("fingerprint-recovered: streak=" + fingerprintUnreachedStreak)
      finishUnlock()
    } else {
      settleFingerprintAttempt(result === PamResult.Error)
    }
  }

  WlSessionLock {
    id: sessionLock

    locked: false

    onSecureStateChanged: {
      root.logEvent("secure=" + secure)
      if (secure) {
        root.pendingSessionLock = false
        sessionLockStabilizeTimer.stop()
        pendingSessionLockTimer.stop()
        root.startFingerprint()
      }
    }

    onLockStateChanged: {
      root.logEvent("session-locked=" + locked)

      if (locked) {
        root.pendingSessionLock = false
        sessionLockStabilizeTimer.stop()
        pendingSessionLockTimer.stop()
      }

      if (!locked && root.lockRequested) {
        root.lockRequested = false
        root.pendingSessionLock = false
        sessionLockStabilizeTimer.stop()
        pendingSessionLockTimer.stop()
        root.resetAuthenticationState()
        root.runWake()
      }
    }

    WlSessionLockSurface {
      id: lockSurface
      color: Commons.Color.background

      LockView {
        id: lockView
        // Keystrokes arrive at the focused surface; Window.active follows it.
        readonly property bool surfaceActive: Window.active
        onSurfaceActiveChanged: root.activeSurfaces = Math.max(0, root.activeSurfaces + (surfaceActive ? 1 : -1))
        Component.onDestruction: if (surfaceActive)
          root.activeSurfaces = Math.max(0, root.activeSurfaces - 1)
        look: root.look
        displayAwake: !root.displayBlanked
        weather: root.weather
        primary: Layout.isPrimary(surfaceActive, root.activeSurfaces > 0, lockSurface.screen !== null)
        onLayoutFellBack: function (error, preset) {
          root.noteLayoutFallback(error, preset)
        }
        anchors.fill: parent
        // Only a picture (or a video's poster) made for this look; otherwise
        // the theme colour. A video's poster is not blurred yet.
        backgroundPath: root.isVideoPicture(root.look) ? (root.videoRequestKey === root.lookVideoKey ? root.videoPosterRender : "") : !root.pictureWanted ? root.lockWallpaperPath : root.pictureRequestKey === root.lookPictureKey ? root.pictureRenderPath : ""
        backgroundPrepared: root.pictureWanted
        // Only the clip made for this look's video and screen.
        videoPath: root.lookVideoKey !== "" && root.videoRequestKey === root.lookVideoKey ? root.videoClipPath : ""
        onVideoFailed: function (reason) {
          root.noteVideoFailure(reason)
        }
        backgroundVersion: root.backgroundVersion
        fingerprintConfigured: root.fingerprintConfigured || root.fingerprintUnavailable
        fingerprintUnavailable: root.fingerprintUnavailable
        authenticatingPassword: root.authenticatingPassword
        failureMessage: root.failureMessage
        failedAttempts: root.failedAttempts
        Connections {
          target: root
          function onPasswordRejected() {
            lockView.passwordRejected()
          }
        }
        inputEnabled: root.lockRequested
        loadBackground: root.locked
        activePlayer: root.activePlayer
        artworkPath: artwork.path
        onArtworkFailed: function (path) {
          artwork.invalidate(path)
        }
        showUserInfo: root.settings.showUserInfo
        timeFormat: root.settings.timeFormat
        passwordText: root.enteredPassword
        userName: root.userName
        userDisplayName: root.userDisplayName
        avatarPath: root.userAvatarRenderPath
        avatarVersion: root.userAvatarVersion
        onPasswordTextEdited: function (password) {
          root.enteredPassword = password
        }
        onSubmitPassword: function (password) {
          root.submitPassword(password)
        }
        onClearFailureRequested: root.failureMessage = ""
        onWakeRequested: root.runWake()
      }
    }
  }

  PanelWindow {
    id: previewWindow
    visible: root.previewVisible || root.previewHolding
    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }
    color: "transparent"
    WlrLayershell.namespace: "foamy-lock-preview"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore
    // While holding (closed, keys still swallowed) the pointer goes through.
    mask: root.previewVisible ? null : previewNoInput

    Region {
      id: previewNoInput
    }

    LockView {
      objectName: "previewView"
      anchors.fill: parent
      visible: root.previewVisible
      // A preview isn't a lock: it never asks for the password.
      showUnlockHint: false
      backgroundPath: root.isVideoPicture(root.pictureLook) ? (root.videoRequestKey === root.previewVideoKey ? root.videoPosterRender : "") : !root.previewPictureKey ? root.lockWallpaperPath : root.pictureRequestKey === root.previewPictureKey ? root.pictureRenderPath : ""
      backgroundPrepared: root.previewPictureKey !== ""
      videoPath: root.previewVideoKey !== "" && root.videoRequestKey === root.previewVideoKey ? root.videoClipPath : ""
      onVideoFailed: function (reason) {
        root.noteVideoFailure(reason)
      }
      backgroundVersion: root.backgroundVersion
      fingerprintConfigured: root.fingerprintConfigured || root.fingerprintUnavailable
      fingerprintUnavailable: root.fingerprintUnavailable
      authenticatingPassword: false
      failureMessage: ""
      failedAttempts: 0
      inputEnabled: false
      loadBackground: root.previewVisible
      activePlayer: root.activePlayer
      artworkPath: artwork.path
      onArtworkFailed: function (path) {
        artwork.invalidate(path)
      }
      showUserInfo: root.settings.showUserInfo
      timeFormat: root.settings.timeFormat
      passwordText: ""
      userName: root.userName
      userDisplayName: root.userDisplayName
      avatarPath: root.userAvatarRenderPath
      avatarVersion: root.userAvatarVersion
      look: root.previewLook || root.look
      weather: root.weather
      primary: true
      onLayoutFellBack: function (error, preset) {
        root.noteLayoutFallback(error, preset)
      }
    }

    // Says what this is: a look on the screen, not a lock.
    Elements.PreviewBanner {
      visible: root.previewVisible
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      anchors.topMargin: FoamyStyle.gap * 3
      maximumWidth: parent.width - FoamyStyle.gap * 4
    }

    MouseArea {
      anchors.fill: parent
      enabled: root.previewVisible
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      onClicked: root.previewVisible = false
    }

    // The overlay holds exclusive keyboard focus, so any key closes it too:
    // without a pointer it would otherwise block the keyboard until hidePreview.
    // While holding, keys are swallowed the same way.
    Item {
      id: previewKeys
      anchors.fill: parent
      focus: true
      Keys.onPressed: function (event) {
        root.previewKeyPressed(event)
      }
    }
  }

  FoamyPeerIpc {
    id: weatherPeer
    // One call at a time (weatherBusy); the omarchy-shell fallback, for a
    // target IpcRegistry can't run, is bounded the same way.
    limit: 1
  }

  // Every weatherPollMs while a shown look has the weather (the display awake).
  Timer {
    interval: root.weatherPollMs
    repeat: true
    running: root.weatherWanted
    onRunningChanged: if (running)
      Qt.callLater(root.pollWeatherIfDue)
    onTriggered: root.pollWeather()
  }

  Timer {
    id: weatherRetryTimer
    interval: root.weatherRetryMs
    onTriggered: if (root.weatherWanted)
      root.requestWeather()
  }

  // The three-hour cutoff applies while a report is held, replies or not.
  Timer {
    interval: 60000
    repeat: true
    running: root.weatherReport !== null
    onTriggered: root.weatherClockMs = Date.now()
  }

  // Any key closes the preview; while holding, keys are only swallowed.
  function previewKeyPressed(event) {
    previewVisible = false
    if (event)
      event.accepted = true
  }

  function endPreviewHold() {
    previewHoldTimer.stop()
    previewHolding = false
  }

  Timer {
    id: previewHoldTimer
    interval: root.previewHoldMs
    onTriggered: root.previewHolding = false
  }

  PamContext {
    id: passwordPam
    config: "omarchy-lock-password"
    user: root.userName

    onResponseRequiredChanged: root.respondToPasswordPrompt()
    onPamMessage: root.respondToPasswordPrompt()

    onCompleted: function (result) {
      root.authenticatingPassword = false
      root.pendingPassword = ""

      if (!root.lockRequested)
        return
      if (result === PamResult.Success) {
        root.passwordAttempt = Service.Closed
        root.finishUnlock()
      } else
        root.handlePasswordFailure(result === PamResult.Failed)
    }

    onError: function (error) {
      root.handlePasswordFailure(false)
    }
  }

  PamContext {
    id: fingerprintPam
    config: "omarchy-lock-fingerprint"
    user: root.userName

    onPamMessage: {
      if (!messageIsError)
        root.noteFingerprintReachedDevice()
    }

    onCompleted: function (result) {
      root.handleFingerprintFinished(result)
    }

    onError: function (error) {
      root.settleFingerprintAttempt(true)
    }
  }

  Timer {
    id: fingerprintRetryTimer
    interval: FingerprintModel.MATCH_RETRY_MS
    repeat: false
    onTriggered: root.startFingerprint()
  }

  // Detect resume both during an active attempt and during backoff.
  Timer {
    id: fingerprintSleepWatch
    interval: 1000
    repeat: true
    running: root.lockRequested && root.fingerprintConfigured && (!root.fingerprintPaused || root.fingerprintAuthenticating)
    property double lastTickMs: 0
    onRunningChanged: lastTickMs = Date.now()
    onTriggered: {
      var now = Date.now()
      var slept = FingerprintModel.spannedSleep(now - lastTickMs, interval)
      lastTickMs = now
      if (slept)
        root.restartFingerprintAfterSleep()
    }
  }

  // Timers stand still through a suspend, so the first tick after a resume
  // sees the wall clock jump (noteResume). Runs only for the seconds after a
  // lock request that a suspend can take to begin.
  Timer {
    id: fingerprintResumeTimer
    interval: 1000
    repeat: true
    property int ticksLeft: 0
    property double lastTickMs: 0
    onTriggered: {
      var now = Date.now()
      var slept = FingerprintModel.spannedSleep(now - lastTickMs, interval)
      lastTickMs = now
      if (slept)
        root.noteResume()
      else if (!root.fingerprintPaused || --ticksLeft <= 0)
        stop()
    }
  }

  Timer {
    id: fingerprintReachTimer
    interval: FingerprintModel.REACH_TIMEOUT_MS
    repeat: false
    onTriggered: root.timeoutFingerprintReach()
  }

  // Match the view's URL, logical size and fill mode so the first lock frame
  // can use an already decoded image. Video uses only a cached still frame.
  Variants {
    model: Quickshell.screens
    Image {
      required property var modelData
      visible: false
      source: width > 0 && height > 0 ? root.lockWallpaperUrl : ""
      width: modelData.width
      height: modelData.height
      sourceSize.width: width
      sourceSize.height: height
      fillMode: Image.PreserveAspectCrop
      asynchronous: true
      cache: true
    }
  }

  Process {
    id: wallpaperProbeProc
    // The helper resolves the link like readlink -f and stats the target:
    // {"ok":true,"path":"/…","signature":"…"}, the signature changing with the
    // file's size, mtime or ctime. Any failure keeps the themed background.
    command: ["timeout", "--kill-after=1s", "2s"].concat(FoamyNative.command(FoamyNative.localPath(Qt.resolvedUrl(".")), "foamy-lock-helper", ["wallpaper", root.currentBackgroundLink]))
    clearEnvironment: true
    environment: ({
        PATH: "/usr/bin",
        LANG: "C.UTF-8"
      })
    stdout: StdioCollector {
      id: backgroundOutput
      waitForEnd: true
    }
    // exited() comes before `running` goes false; a command that couldn't
    // start reports only the latter, and is settled as a failure there.
    property bool exitSeen: false
    onExited: function (exitCode, exitStatus) {
      exitSeen = true
      finish(exitCode, exitStatus)
    }
    onRunningChanged: {
      if (running || exitSeen) {
        exitSeen = false
        return
      }
      finish(-1, 1)
    }
    // exitCode -1: the probe couldn't start.
    function finish(exitCode, exitStatus) {
      var data = null
      if (FoamyNative.unavailable(exitCode)) {
        root.wallpaperHelperUnavailable = true
      } else if (exitCode === 0 && exitStatus === 0) {
        try {
          data = JSON.parse(backgroundOutput.text)
        } catch (error) {
          data = null
        }
      }
      if (!data || data.ok !== true || typeof data.path !== "string" || data.path[0] !== "/" || typeof data.signature !== "string" || data.signature.length === 0) {
        root.backgroundPath = ""
        root.videoPosterPath = ""
        root.wallpaperError = root.wallpaperHelperUnavailable ? "helper-unavailable" : "wallpaper-unavailable"
      } else {
        if (data.path !== root.backgroundPath || data.signature !== root.backgroundSignature) {
          root.videoPosterPath = ""
          root.backgroundPath = data.path
          root.backgroundSignature = data.signature
          root.backgroundVersion += 1
        }
        root.wallpaperError = ""
        root.refreshPoster()
      }
      if (root.backgroundProbePending) {
        if (exitCode === -1)
          Qt.callLater(root.refreshBackground)
        else
          root.refreshBackground()
      }
    }
  }

  Process {
    id: posterProc
    property string sourcePath: ""
    property string sourceSignature: ""
    property string request: ""
    // A video Omarchy wallpaper's still: the poster of the helper's
    // video-probe (the same sandboxed probe and cache as a picture source's
    // video), never a decoder outside the sandbox. Its own limit is 60 s.
    command: ["timeout", "--kill-after=1s", "65s"].concat(root.posterProbeCommand)
    clearEnvironment: true
    environment: ({
        HOME: root.home,
        XDG_CACHE_HOME: Quickshell.env("XDG_CACHE_HOME") || root.home + "/.cache",
        PATH: "/usr/bin",
        LANG: "C.UTF-8"
      })
    onStarted: {
      write(request + "\n")
      stdinEnabled = false
    }
    stdout: StdioCollector {
      id: posterOutput
      waitForEnd: true
    }
    // exited() comes before `running` goes false; a command that couldn't
    // start reports only the latter, and is settled as a failure there.
    property bool exitSeen: false
    onExited: function (exitCode, exitStatus) {
      exitSeen = true
      finish(exitCode, exitStatus)
    }
    onRunningChanged: {
      if (running || exitSeen) {
        exitSeen = false
        return
      }
      finish(-1, 1)
    }
    // exitCode -1: the probe couldn't start.
    function finish(exitCode, exitStatus) {
      // A theme can change during extraction; never show the previous theme's frame.
      if (sourcePath !== root.backgroundPath || sourceSignature !== root.backgroundSignature) {
        if (exitCode === -1)
          Qt.callLater(root.refreshPoster)
        else
          root.refreshPoster()
        return
      }
      var result = Model.videoProbeResult(exitCode === 0 && exitStatus === 0 ? posterOutput.text : "", root.videoCacheDirectory)
      if (result.ok && result.poster) {
        root.videoPosterPath = result.poster
        root.wallpaperError = ""
      } else {
        root.videoPosterPath = ""
        root.wallpaperError = FoamyNative.unavailable(exitCode) ? "video-poster-unavailable" : "video-poster-failed"
      }
    }
  }

  Process {
    id: passwdIdentityProc
    command: root.identityDeadline.concat(["getent", "passwd", root.userName])
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyPasswdIdentity(text)
    }
    // `running` going false is the one end, after an exit or a command that
    // couldn't start alike: AccountsService is asked next either way.
    onRunningChanged: {
      if (!running && root.userName && !accountsIdentityProc.running)
        accountsIdentityProc.running = true
    }
  }

  Process {
    id: accountsIdentityProc
    // AccountsService owns the desktop-facing real name and avatar. getent and
    // ~/.face remain usable when the service or its optional fields are absent.
    command: root.identityDeadline.concat(["bash", "-c", "uid=$(id -u -- \"$1\") || exit 1; exec busctl --system --json=short get-property org.freedesktop.Accounts \"/org/freedesktop/Accounts/User${uid}\" org.freedesktop.Accounts.User RealName IconFile UserName HomeDirectory", "lock-identity", root.userName])
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyAccountsIdentity(text)
    }
  }

  Process {
    id: pictureProc
    property string request: ""
    // The helper's own job limit is 9 s.
    command: ["timeout", "--kill-after=1s", "12s"].concat(FoamyNative.command(FoamyNative.localPath(Qt.resolvedUrl(".")), "foamy-lock-helper", ["artwork"]))
    clearEnvironment: true
    environment: ({
        HOME: root.home,
        XDG_CACHE_HOME: Quickshell.env("XDG_CACHE_HOME") || root.home + "/.cache",
        PATH: "/usr/bin",
        LANG: "C.UTF-8"
      })
    onStarted: {
      write(request + "\n")
      stdinEnabled = false
    }
    stdout: StdioCollector {
      id: pictureOutput
      waitForEnd: true
    }
    // exited() comes before `running` goes false; a command that couldn't
    // start reports only the latter, and is settled as a failure there.
    property bool exitSeen: false
    onRunningChanged: {
      if (running || exitSeen) {
        exitSeen = false
        return
      }
      // Asked again by the next refresh, as a key not yet prepared.
      root.applyPictureResult("")
      root.pictureRequestKey = ""
      if (root.picturePending) {
        root.picturePending = false
        Qt.callLater(root.refreshPicture)
      }
    }
    onExited: function (exitCode) {
      exitSeen = true
      if (FoamyNative.unavailable(exitCode)) {
        root.pictureHelperUnavailable = true
        root.applyPictureResult('{"ok":false,"error":"helper-unavailable"}')
      } else {
        root.applyPictureResult(pictureOutput.text)
      }
      if (root.picturePending) {
        root.picturePending = false
        root.refreshPicture()
      }
    }
  }

  Process {
    id: videoProc
    property string request: ""
    // The helper's own job limit is 60 s (hashing up to 2 GiB, ffprobe and
    // the poster, each in its sandbox).
    command: ["timeout", "--kill-after=1s", "65s"].concat(FoamyNative.command(FoamyNative.localPath(Qt.resolvedUrl(".")), "foamy-lock-helper", ["video-probe"]))
    clearEnvironment: true
    environment: ({
        HOME: root.home,
        XDG_CACHE_HOME: Quickshell.env("XDG_CACHE_HOME") || root.home + "/.cache",
        PATH: "/usr/bin",
        LANG: "C.UTF-8"
      })
    onStarted: {
      write(request + "\n")
      stdinEnabled = false
    }
    stdout: StdioCollector {
      id: videoOutput
      waitForEnd: true
    }
    // exited() comes before `running` goes false; a command that couldn't
    // start reports only the latter, and is settled as a failure there.
    property bool exitSeen: false
    onRunningChanged: {
      if (running || exitSeen) {
        exitSeen = false
        return
      }
      root.applyVideoResult("", videoProc.request)
      if (root.videoRequestKey === videoProc.request)
        root.videoRequestKey = ""
      if (root.videoPending) {
        root.videoPending = false
        Qt.callLater(root.refreshVideo)
      }
    }
    onExited: function (exitCode) {
      exitSeen = true
      if (FoamyNative.unavailable(exitCode)) {
        root.videoHelperUnavailable = true
        root.applyVideoResult('{"ok":false,"error":"helper-unavailable"}', videoProc.request)
      } else {
        root.applyVideoResult(videoOutput.text, videoProc.request)
      }
      if (root.videoPending) {
        root.videoPending = false
        root.refreshVideo()
      }
    }
  }

  Process {
    id: avatarThumbnailProc
    property string request: ""
    command: ["timeout", "--kill-after=1s", "10s"].concat(FoamyNative.command(FoamyNative.localPath(Qt.resolvedUrl(".")), "foamy-lock-helper", ["artwork"]))
    clearEnvironment: true
    environment: ({
        HOME: root.home,
        XDG_CACHE_HOME: Quickshell.env("XDG_CACHE_HOME") || root.home + "/.cache",
        PATH: "/usr/bin",
        LANG: "C.UTF-8"
      })
    onStarted: {
      write(request + "\n")
      stdinEnabled = false
    }
    stdout: StdioCollector {
      id: avatarOutput
      waitForEnd: true
    }
    // exited() comes before `running` goes false; a command that couldn't
    // start reports only the latter, and is settled as a failure there.
    property bool exitSeen: false
    onRunningChanged: {
      if (running || exitSeen) {
        exitSeen = false
        return
      }
      root.applyAvatarResult("")
      if (root.avatarThumbnailPending) {
        root.avatarThumbnailPending = false
        Qt.callLater(root.refreshAvatarThumbnail)
      }
    }
    onExited: function (exitCode) {
      exitSeen = true
      if (FoamyNative.unavailable(exitCode)) {
        root.avatarHelperUnavailable = true
        root.applyAvatarResult('{"ok":false,"error":"helper-unavailable"}')
      } else {
        root.applyAvatarResult(avatarOutput.text)
      }

      if (avatarThumbnailPending) {
        avatarThumbnailPending = false
        refreshAvatarThumbnail()
      }
    }
  }

  // The probe hands fprintd-list's raw output (errors included) to
  // classifyProbe, which answers yes, no, or unknown; only a definitive
  // answer may change fingerprintConfigured. See applyFingerprintProbe.
  // A probe cut off at its deadline (timeout's 124 or 137) or one that
  // couldn't start is no answer: "unknown", asked again.
  Process {
    id: fingerprintCheckProc
    command: root.fingerprintProbeDeadline.concat(["bash", "-c", "if [[ -f /etc/pam.d/omarchy-lock-fingerprint ]] && command -v fprintd-list >/dev/null 2>&1; then LC_ALL=C fprintd-list \"$USER\" 2>&1; else echo no; fi"])
    stdout: StdioCollector {
      id: fingerprintCheckStdout
      waitForEnd: true
    }
    property bool exitSeen: false
    onExited: function (exitCode, exitStatus) {
      exitSeen = true
      root.applyFingerprintProbe(exitCode === 124 || exitCode === 137 ? "" : fingerprintCheckStdout.text)
    }
    onRunningChanged: {
      if (running || exitSeen) {
        exitSeen = false
        return
      }
      root.applyFingerprintProbe("")
    }
  }

  // Retries a probe that could not reach fprintd, paced like the attempt
  // retries so a daemon that stays unreachable is asked about ever less often.
  Timer {
    id: fingerprintRecheckTimer
    interval: FingerprintModel.ERROR_RETRY_BASE_MS
    repeat: false
    onTriggered: root.refreshFingerprintStatus()
  }

  // bash reads its parent (this shell) and becomes timeout, which runs the
  // check in its own process group and stops all of it after 10 s.
  Process {
    id: strandedLockCheckProc
    command: ["bash", "-c", "exec timeout --kill-after=1s 10s omarchy-hyprland-session-lock-stranded \"$PPID\""]
    onExited: function (exitCode) {
      // No output to read the lock off yet, or no answer in time (timeout's
      // 124 and 137): the retries ask again.
      if (exitCode === 2 || exitCode === 124 || exitCode === 137)
        return
      root.strandedLockResolved = true

      // A lock taken while this was in flight is this shell's own.
      root.strandedLock = exitCode === 0 && !root.currentlyLocked()
      root.recoverStrandedLock()
    }
  }

  // The display commands' one owner (requestDisplay, startDisplayCommand
  // and displayCommandEnded change it). Its phase: "idle", "waking",
  // "blanking", "overlapping" (a wake beside a blank), "settling" (one of
  // an overlap still runs, or a blank waits behind a wake), "checking" (a
  // wake's display check) or "ending" (an end not handled yet).
  QtObject {
    id: displayCommands
    // The latest request, and the command that started last ("wake",
    // "blank" or "" before any).
    property string wanted: ""
    property string started: ""
    // A wake started while a blank ran, until the next command starts alone.
    property bool overlapped: false
    // Each wake request with its own tries, and the one the wake started
    // last belongs to.
    property int wakeRequest: 0
    property int startedWakeRequest: 0
    readonly property bool unsettled: overlapped || started !== wanted || (wanted === "wake" && startedWakeRequest !== wakeRequest)
    // The running wake's exit code (-1 until it exits), whether its display
    // check runs (and the latest check's number) and what its exit said
    // meanwhile, the tries left for the latest wake request, and how that
    // request went: "pending", "ok", "retrying", "failed" ("" after a blank
    // request).
    property int wakeExitCode: -1
    property bool checkingWake: false
    property int checkGeneration: 0
    property string wakeFailure: ""
    property int wakeRetriesLeft: 0
    property string wakeResult: ""
    // A process that ended, until its end is handled (a call later).
    property bool wakeEnding: false
    property bool blankEnding: false
    property bool checkEnding: false
    readonly property string phase: {
      if (!wakeProcess.running && !blankProcess.running) {
        if (checkingWake)
          return "checking"
        return wakeEnding || blankEnding || checkEnding ? "ending" : "idle"
      }
      if (wakeProcess.running && blankProcess.running)
        return "overlapping"
      if (unsettled)
        return "settling"
      return wakeProcess.running ? "waking" : "blanking"
    }
  }

  // `running` going false is the one end, after an exit or a command that
  // couldn't start alike. Only the wake's exit code counts (wakeEnded).
  Process {
    id: wakeProcess
    command: root.wakeDeadline.concat(["bash", "-c", "omarchy-system-wake"])
    onExited: function (exitCode) {
      displayCommands.wakeExitCode = exitCode
    }
    onRunningChanged: if (!running) {
      displayCommands.wakeEnding = true
      Qt.callLater(root.wakeEnded)
    }
  }

  // The wake's display check (wakeEnded): every monitor, disabled or not,
  // with its DPMS state.
  Process {
    id: wakeCheckProc
    property int generation: 0
    property bool succeeded: false
    // One byte beyond the limit distinguishes an oversized reply from a
    // complete one, even when the first 64 KiB already forms valid JSON.
    command: root.wakeCheckDeadline.concat(["bash", "-o", "pipefail", "-c", "hyprctl monitors all -j | head -c 65537 | jq -ejRs 'select(utf8bytelength <= 65536)'"])
    onExited: function (exitCode) {
      succeeded = exitCode === 0
    }
    stdout: StdioCollector {
      id: wakeCheckOutput
      waitForEnd: true
    }
    onRunningChanged: if (!running) {
      displayCommands.checkEnding = true
      Qt.callLater(root.wakeCheckEnded)
    }
  }

  Process {
    id: blankProcess
    command: root.blankDeadline.concat(["bash", "-c", "omarchy-brightness-keyboard off; omarchy-brightness-display off"])
    onRunningChanged: if (!running) {
      displayCommands.blankEnding = true
      Qt.callLater(root.blankFinished)
    }
  }

  Timer {
    id: idleBlankTimer
    // A resume reaches the lock as soon as the kernel thaws, seconds before
    // the panel lights (on NVIDIA it waits out a VT switch and a modeset),
    // so after one the display gets at least this run-up, as Omarchy's own
    // lock gives it, even with a shorter blankAfterSec.
    readonly property int resumeMs: 15000
    property int runUpMs: 0
    interval: waitingForIdle ? 1000 : Math.max(root.settings.blankAfterSec === null ? 30000 : root.settings.blankAfterSec * 1000, runUpMs)
    repeat: false
    property double armedAt: 0
    property bool waitingForIdle: false
    function spannedSleep() {
      return FingerprintModel.spannedSleep(Date.now() - armedAt, interval)
    }
    onTriggered: checkDeadline()
    function checkDeadline() {
      stop()
      if (!root.lockRequested || root.authenticatingPassword || root.settings.blankAfterSec === null)
        return
      if (spannedSleep()) {
        root.armBlankTimer(resumeMs)
        return
      }
      // A bound key may never reach the lock surface. Wait for the idle
      // edge so the next key wakes the reader. Keep sampling the clock
      // while waiting to distinguish a held key from a suspend.
      waitingForIdle = !lockInputMonitor.isIdle
      if (waitingForIdle) {
        armedAt = Date.now()
        restart()
        return
      }
      root.runBlank()
    }
  }

  // The compositor's input idle state while locked. Omarchy's idle service
  // and Hyprland's DPMS settings light the display on input without
  // runWake, and input the lock surface never sees (a key that only woke
  // the display) left displayBlanked set with no countdown: the display
  // stayed lit until unlock. This hears every input, so the first one after
  // a blank wakes the lock, which counts down again. It ignores inhibitors,
  // which would hide input (a fullscreen game or video behind the lock).
  // Enabled for the whole lock, so it is already idle when the display
  // blanks and the next input, however soon, reads as activity.
  IdleMonitor {
    id: lockInputMonitor
    enabled: root.lockRequested
    timeout: 1
    respectInhibitors: false
    onIsIdleChanged: {
      if (!root.lockRequested)
        return
      if (isIdle) {
        if (idleBlankTimer.running && idleBlankTimer.waitingForIdle)
          idleBlankTimer.checkDeadline()
        return
      }
      if (root.displayBlanked)
        root.logEvent("wake: input while blanked")
      else if (displayCommands.wakeResult === "failed")
        root.logEvent("wake: input after a failed wake")
      else
        return
      root.runWake()
    }
  }

  // A display lit with no input while the lock has it blanked: Omarchy's
  // idle service runs omarchy-system-wake when its monitor, which respects
  // idle inhibitors, sees activity (an inhibitor that appears), and
  // lockInputMonitor hears no input then, so the display stayed lit until
  // the next input. Hyprland sends no event for DPMS, so the lock reads its
  // monitor list while it has the display blanked and neither its own blank
  // nor its wake runs (they change the display themselves): once when its
  // own blank ends (blankFinished), then every 5 s. Each read is one request
  // on Hyprland's socket through Quickshell, with no process. Every 5 s: a
  // display lit that way stays lit for the countdown plus at most 5 s, for
  // 720 small requests an hour of blanking. With blanking off
  // nothing would blank the display again, so nothing is read.
  Timer {
    id: displayPowerWatch
    interval: root.displayWatchMs
    repeat: true
    running: root.hyprlandIpc !== null && root.lockRequested && root.displayBlanked && root.settings.blankAfterSec !== null && !blankProcess.running && !wakeProcess.running
    // The wall clock at the start and at the end of each read
    // (endDisplayPowerRead).
    property double lastSeenMs: 0
    onRunningChanged: {
      lastSeenMs = Date.now()
      // A wake, an unlock or a blank of the lock's own drops a read that
      // has no answer yet.
      if (!running)
        displayPowerRead.stop()
    }
    onTriggered: root.readDisplayPower()
  }

  // A display watch read waiting for Hyprland's answer. Hyprland answers in
  // milliseconds, so a read without an answer by then failed: Quickshell
  // sends no new request while one is unanswered, and keeps no monitors
  // after an answer it can't parse. While its list has no monitor, an answer
  // shows the same way, as no lastIpcObject changes; the answer that empties
  // the list ends its read as unreadable. Shorter than the watch's interval,
  // so reads never overlap.
  Timer {
    id: displayPowerRead
    interval: root.displayReadMs
    repeat: false
    onTriggered: {
      root.endDisplayPowerRead()
      root.noteDisplayWatchProblem("no-answer")
    }
  }

  Timer {
    id: sessionLockStabilizeTimer
    interval: 500
    repeat: false
    onTriggered: root.requestSessionLock()
  }

  Timer {
    id: pendingSessionLockTimer
    interval: 100
    repeat: true
    onTriggered: root.requestSessionLock()
  }

  Timer {
    id: strandedLockRetryTimer
    interval: 500
    repeat: true
    // Covers the compositor settling; screens coming back re-arm it.
    readonly property int budget: 20
    property int remaining: 20
    running: !root.strandedLockResolved && remaining > 0

    function rearm() {
      if (!root.strandedLockResolved)
        remaining = budget
    }

    onTriggered: {
      remaining -= 1
      root.checkStrandedLock()
    }
  }

  Connections {
    target: Quickshell
    function onScreensChanged() {
      var screens = root.realScreenCount()
      // Only an arriving display wakes the reader; unplugging one must not.
      if (root.lockRequested && screens > root.knownScreenCount) {
        // A reconnect can beat both resume watches. Check before unpausing.
        if (root.fingerprintPaused && root.wakeSpannedSleep()) {
          root.noteResume()
        } else {
          root.armBlankTimer(root.passiveWakeRunUp())
          root.resumeFingerprint()
        }
      }
      root.knownScreenCount = screens
      root.requestSessionLock()
      root.refreshPicture()
      root.refreshVideoScreens()

      // A monitor still coming up has no workspace, so cannot answer yet.
      strandedLockRetryTimer.rearm()
      root.checkStrandedLock()
    }
  }

  onAuthenticatingPasswordChanged: {
    if (!lockRequested)
      return
    if (authenticatingPassword)
      idleBlankTimer.stop()
    else
      armBlankTimer()
  }

  // Service entries are not exposed through the scoped shell API. Watch the
  // same shell.json as Omarchy and retain the last valid preferences on errors.
  FileView {
    id: configFile
    path: root.configPath
    watchChanges: true
    printErrors: false
    onLoaded: root.applyConfiguration(text())
    onFileChanged: reload()
    onLoadFailed: {
      root.entryState = "unreadable"
      root.configError = "Cannot read " + root.configPath
      console.warn("foamy.lock: " + root.configError + "; keeping previous settings")
    }
  }

  FileView {
    path: "/etc/pam.d/omarchy-lock-password"
    watchChanges: true
    printErrors: false
    onLoaded: root.passwordPamConfigured = true
    onLoadFailed: root.passwordPamConfigured = false
    onFileChanged: reload()
  }

  // No lock before PAM is known good. An answer from before then may be stale --
  // the failsafe can be cleared from a TTY -- so re-ask rather than act on it.
  onPasswordPamConfiguredChanged: {
    if (!passwordPamConfigured)
      return
    strandedLock = false
    strandedLockResolved = false
    strandedLockRetryTimer.rearm()
    checkStrandedLock()
  }

  // Lock Studio's launcher entry: once per shell start, a while after it so
  // it doesn't add to the start, the helper adds or refreshes the entry
  // (`studio ensure`: nothing after `studio uninstall`, no write when it is
  // current, and a file the user edited is left as it is: "modified"). The
  // entry removes itself once the plugin is gone.
  property string launcherAction: ""
  Timer {
    id: launcherTimer
    interval: 20000
    running: true
    onTriggered: launcherProc.running = true
  }
  Process {
    id: launcherProc
    command: ["timeout", "--kill-after=1s", "5s"].concat(FoamyNative.command(FoamyNative.localPath(Qt.resolvedUrl(".")), "foamy-lock-helper", ["studio", "ensure"]))
    clearEnvironment: true
    environment: ({
        HOME: root.home,
        XDG_DATA_HOME: Quickshell.env("XDG_DATA_HOME") || root.home + "/.local/share",
        XDG_STATE_HOME: Quickshell.env("XDG_STATE_HOME") || root.home + "/.local/state",
        PATH: "/usr/bin",
        LANG: "C.UTF-8"
      })
    stdout: StdioCollector {
      id: launcherOutput
      waitForEnd: true
    }
    onExited: function (exitCode, exitStatus) {
      var data = null
      try {
        data = JSON.parse(launcherOutput.text)
      } catch (error) {
        data = null
      }
      root.launcherAction = data && data.ok === true && typeof data.action === "string" ? data.action : "error:" + (data && typeof data.code === "string" ? data.code : String(exitCode))
    }
  }

  Component.onCompleted: {
    knownScreenCount = realScreenCount()
    refreshBackground()
    refreshFingerprintStatus()
    refreshUserIdentity()
    checkStrandedLock()
    Qt.callLater(checkLockRoute)
  }

  function statusJson() {
    checkLockRoute()
    var reasons = conflictReasons()
    return JSON.stringify({
      settings: root.settings,
      configError: root.configError,
      preset: root.look.preset,
      look: root.look,
      lookError: root.lookError,
      layoutError: root.layoutError,
      fallbackPreset: root.fallbackPreset,
      activeSurfaces: root.activeSurfaces,
      previewPreset: root.previewLook ? root.previewLook.preset : "",
      // User presets: their ids and names, the items skipped, the link.
      userPresets: root.userPresets.map(function (preset) {
        return {
          id: preset.id,
          name: preset.name
        }
      }),
      userPresetsInvalid: root.userPresetsInvalid,
      userPresetsError: root.userPresetsError,
      userPreset: root.userPresetLink,
      launcher: root.launcherAction,
      // Never the place name: status is readable by any local process.
      weather: {
        state: root.weatherState,
        shown: root.weather !== null,
        polls: root.weatherPolls,
        updatedAt: root.weatherReport ? new Date(root.weatherReport.updatedAtMs).toISOString() : ""
      },
      locked: root.currentlyLocked(),
      requested: root.lockRequested,
      pending: root.pendingSessionLock,
      sessionLocked: sessionLock.locked,
      secure: sessionLock.secure,
      realScreens: root.realScreenCount(),
      passwordPam: root.passwordPamConfigured,
      fingerprint: root.fingerprintConfigured,
      fingerprintUnavailable: root.fingerprintUnavailable,
      fingerprintPaused: root.fingerprintPaused,
      displayBlanked: root.displayBlanked,
      // The latest wake request: "pending", "ok", "retrying" or "failed"
      // ("" before any, or after a blank request).
      displayWake: displayCommands.wakeResult,
      authenticating: root.authenticating,
      wallpaperError: root.wallpaperError,
      artworkState: artwork.state,
      artworkError: artwork.error,
      userName: root.userName,
      displayName: root.userDisplayName || root.userName,
      avatarPath: root.userAvatarPath,
      avatarRenderPath: root.userAvatarRenderPath,
      avatarError: root.avatarError,
      pictureError: root.pictureError,
      picturePath: root.pictureRenderPath,
      // A video background: the probe's poster and clip ("" without), why
      // not, and the last view to give up on the clip ("error", "stall").
      video: {
        poster: root.videoPosterRender,
        clip: root.videoClipPath,
        error: root.videoError,
        failure: root.videoFailure,
        request: root.videoRequestKey ? JSON.parse(root.videoRequestKey) : null
      },
      conflict: reasons.length > 0,
      conflictReasons: reasons,
      ipcFastPath: IpcResolver.fastPath(root),
      // 4.5: this plugin answers the "lock" target on the omarchy-shell socket.
      ipcRouteFirst: lockRoute.answering,
      lastEvent: root.lastEvent,
      lastEventAt: root.lastEventAt
    })
  }

  // Keep the host IPC contract used by Omarchy lock and idle commands. On 4.5
  // FoamyIpc also registers with IpcRegistry, so omarchy-shell reaches this
  // over the shell socket, including omarchy-system-sleep-lock's pre-suspend
  // poll. Only lock, isLocked, wake, status, preview and hidePreview exist:
  // nothing here can unlock.
  FoamyIpc {
    id: lockIpc
    target: "lock"

    function lock(): string {
      root.checkLockRoute()
      if (!root.passwordPamConfigured)
        return "missing-pam"
      // The pre-suspend service requests a lock even when already locked.
      if (root.currentlyLocked())
        root.noteSleepRequested()
      if (!root.currentlyLocked() && !root.beginLock())
        return "failed"
      return "ok"
    }

    function isLocked(): string {
      return root.currentlyLocked() ? "true" : "false"
    }

    // Omarchy 4.6's omarchy-system-lid-open: "ok" when the lock woke the
    // display (and the reader, and its countdown blanks it again), anything
    // else and the script runs omarchy-system-wake itself. Unlocked there is
    // nothing of the lock's to wake.
    function wake(): string {
      if (!root.currentlyLocked())
        return "unlocked"
      root.runRequestedWake()
      return "ok"
    }

    function status(): string {
      return root.statusJson()
    }

    function preview(): string {
      // Like previewLook and previewPreset: no overlay over a real lock.
      if (root.currentlyLocked())
        return "locked"
      root.refreshBackground()
      root.refreshFingerprintStatus()
      root.refreshUserIdentity()
      root.previewLook = null
      root.previewVisible = true
      root.openWeather()
      return "ok"
    }

    function hidePreview(): string {
      root.previewVisible = false
      root.previewLook = null
      return "ok"
    }
  }

  // Re-claims the front of IpcRegistry's "lock" list on start, on
  // checkLockRoute() and every few seconds on 4.5 (a short array scan), so a
  // lock service registered or promoted later cannot take the route over.
  FoamyIpcPreference {
    id: lockRoute
    handler: lockIpc
    onOthersChanged: Qt.callLater(root.checkLockRoute)
  }

  // A target only this plugin uses, so its status (and the conflict flag)
  // stays reachable even if another lock service answers "lock".
  FoamyIpc {
    id: foamyLockIpc
    target: "foamy.lock"

    function status(): string {
      return root.statusJson()
    }

    // The preview overlay with a built-in preset instead of the saved look.
    // Nothing is saved; `lock preview` and hidePreview go back to the look.
    // Like the rest of IPC, nothing here can unlock.
    // Everything an editor needs to offer choices without hard-coding them:
    // elements, zones, styles, the element keys and their limits, presets (with
    // their looks and thumbnails), background sources and the saved look.
    // Read-only. Version 2 added elementLimits (scale, opacity, offset, glass,
    // screens; see Layout.elementLimits). Version 3 added the weather element,
    // the new date and calendar styles, each element's own keys
    // (elementKeysFor; their values and defaults in elementLimits.*.options),
    // statusItems, and weather: whether Foamy Weather answers here
    // (`target`: a foamy.weather target is registered; `state`: the last
    // answer's, see weatherState). Version 4 added shapes (background.shapes):
    // shapeKinds, shapeLimits (Layout.shapeCatalog: keys, limits, defaults
    // and the values each key takes) and templates (each template's shapes);
    // backgroundDecor stays for older clients (a look may still say decor).
    // Version 5 added the field's width, height, textSize, submit, mask and
    // hint; a range key's options entry is { min, max, step, default }.
    // Version 6 added every element's align (elementLimits: align) and
    // the field's textAlign.
    function catalog(): string {
      var dir = FoamyNative.localPath(Qt.resolvedUrl("."))
      var presets = []
      for (var i = 0; i < Layout.SELECTABLE_PRESETS.length; i++) {
        var name = Layout.SELECTABLE_PRESETS[i]
        presets.push({
          name: name,
          look: Layout.preset(name),
          thumbnail: dir + "/previews/presets/" + name + ".png"
        })
      }
      var keysFor = {}
      for (var e = 0; e < Layout.ELEMENTS.length; e++)
        keysFor[Layout.ELEMENTS[e]] = Layout.elementKeys(Layout.ELEMENTS[e])
      return JSON.stringify({
        version: 7,
        elements: Layout.ELEMENTS,
        elementKeys: Layout.ELEMENT_KEYS,
        elementKeysFor: keysFor,
        statusItems: Layout.STATUS_ITEMS,
        weather: {
          target: IpcResolver.handlersFor(root, "foamy.weather").length > 0,
          state: root.weatherState
        },
        elementLimits: Layout.elementLimits(),
        screens: Layout.SCREENS,
        zones: Layout.ZONES,
        passwordZones: Layout.PASSWORD_ZONES,
        styles: Layout.STYLES,
        presets: presets,
        backgroundSources: Layout.BACKGROUND_SOURCES,
        backgroundAnimations: Layout.DRAWN_SOURCES,
        backgroundColors: Layout.THEME_COLORS,
        backgroundDecor: Layout.DECORATIONS,
        shapeKinds: Layout.SHAPE_KINDS,
        shapeLimits: Layout.shapeCatalog(),
        templates: Layout.templates(),
        glassTints: Layout.GLASS_TINTS,
        defaultPreset: Layout.DEFAULT_PRESET,
        // Cover art (additive): the settings' mode (Model.coverArtMode:
        // off, player, spotify or custom) and what setCoverArt takes.
        coverArt: Model.coverArtMode(root.settings),
        coverArtModes: Model.COVER_ART_MODES,
        // Video backgrounds: background.motion and its defaults (additive).
        backgroundMotions: Layout.MOTIONS,
        backgroundDefaults: Layout.BACKGROUND_DEFAULTS,
        look: root.look,
        lookError: root.lookError,
        // User presets (R2-2): newest first, the items skipped, the link
        // and the limits of savePreset.
        userPresets: root.catalogUserPresets(dir),
        userPresetsInvalid: root.userPresetsInvalid,
        userPresetsError: root.userPresetsError,
        userPreset: root.userPresetLink,
        userPresetLimits: {
          count: Layout.USER_PRESET_LIMIT,
          bytes: Layout.USER_PRESETS_BYTES,
          name: Layout.USER_PRESET_NAME_LENGTH
        }
      })
    }

    // The preview overlay with an unsaved look: a JSON object with the same
    // keys as the foamy.lock entry (preset, layout, background, glass),
    // validated by the same rules. Nothing is saved; nothing can unlock.
    function previewLook(look: string): string {
      var entry = null
      var text = String(look || "")
      var big = Layout.ipcArgumentError(text)
      if (big)
        return "invalid: " + big
      try {
        entry = JSON.parse(text)
      } catch (error) {
        return "invalid-json"
      }
      var parsed = Layout.parseLook(entry)
      if (!parsed.valid)
        return "invalid: " + parsed.error
      if (root.currentlyLocked())
        return "locked"
      root.refreshBackground()
      root.refreshFingerprintStatus()
      root.refreshUserIdentity()
      root.previewLook = parsed.look
      root.previewVisible = true
      root.openWeather()
      return "ok"
    }

    // Save a look from an editor: the foamy.lock entry's look keys (preset,
    // layout, background, glass) and `userPreset` (the user preset it came
    // from), validated like shell.json. They replace the entry's look keys
    // (omitted ones are removed, so a reset drops its overrides, and a look
    // saved without `userPreset` drops the link); every other setting in the
    // entry is kept. Written through Omarchy's own updateEntryInline
    // (FileView atomicWrites: a symlinked shell.json stays a symlink), so
    // the change comes back through the normal config watch. "write-failed"
    // when Omarchy would skip the write (shell.json unreadable). Nothing here
    // can unlock.
    function saveLook(look: string): string {
      var keys = ["preset", "layout", "background", "glass", "userPreset"]
      var request = null
      var text = String(look || "")
      var big = Layout.ipcArgumentError(text)
      if (big)
        return "invalid: " + big
      try {
        request = JSON.parse(text)
      } catch (error) {
        return "invalid-json"
      }
      if (!request || typeof request !== "object" || Array.isArray(request))
        return "invalid: expected an object"
      for (var key in request)
        if (keys.indexOf(key) === -1)
          return "invalid: unknown key " + key
      var parsed = Layout.parseLook(request)
      if (!parsed.valid)
        return "invalid: " + parsed.error
      if (request.userPreset !== undefined && Layout.userPresetIdError(request.userPreset))
        return "invalid: userPreset must be a user preset's id"
      if (root.currentlyLocked())
        return "locked"
      var base = root.writableEntry()
      if (typeof base === "string")
        return base
      var next = {}
      for (var existing in base)
        if (existing !== "id" && keys.indexOf(existing) === -1)
          next[existing] = base[existing]
      for (var i = 0; i < keys.length; i++)
        if (request[keys[i]] !== undefined)
          next[keys[i]] = request[keys[i]]
      return root.writeEntry(next)
    }

    // A built-in preset by name, or a user preset as `user:<id>`.
    function previewPreset(name: string): string {
      var user = String(name).indexOf("user:") === 0 ? Layout.findUserPreset(root.userPresets, String(name).slice(5)) : null
      if (!user && Layout.SELECTABLE_PRESETS.indexOf(name) === -1)
        return "unknown-preset"
      if (root.currentlyLocked())
        return "locked"
      root.refreshBackground()
      root.refreshFingerprintStatus()
      root.refreshUserIdentity()
      root.previewLook = user ? user.effective : Layout.preset(name)
      root.previewVisible = true
      root.openWeather()
      return "ok"
    }

    // User presets (Layout.js, "user presets"), one item per call, merged
    // into the entry as last read: the list itself never crosses IPC (an
    // argument is at most 64 KiB). The replies are saveLook's (ok,
    // unchanged, invalid-json, invalid: …, locked, unsupported, no-entry,
    // write-failed) plus full (50 presets), too-large (256 KiB of presets)
    // and unknown-preset (renamePreset). Nothing here can unlock.

    // `preset`: { id, name, look }, `look` with the look keys saveLook takes
    // but `userPreset`. The id is the caller's own, so a retry is the same
    // save ("unchanged" once the first landed). A known id is updated where
    // it is; a new one goes first.
    function savePreset(preset: string): string {
      var item = null
      var text = String(preset || "")
      var big = Layout.ipcArgumentError(text)
      if (big)
        return "invalid: " + big
      try {
        item = JSON.parse(text)
      } catch (error) {
        return "invalid-json"
      }
      var problem = Layout.userPresetError(item)
      if (problem)
        return "invalid: " + problem
      if (root.currentlyLocked())
        return "locked"
      var base = root.writableEntry()
      if (typeof base === "string")
        return base
      var change = Layout.savingPreset(base, item)
      return change.error || root.writeEntry(change.entry)
    }

    function renamePreset(presetId: string, name: string): string {
      var problem = Layout.userPresetIdError(presetId) || Layout.userPresetNewNameError(name)
      if (problem)
        return "invalid: " + problem
      if (root.currentlyLocked())
        return "locked"
      var base = root.writableEntry()
      if (typeof base === "string")
        return base
      var change = Layout.renamingPreset(base, presetId, name)
      return change.error || root.writeEntry(change.entry)
    }

    // Cover art (Lock Studio's choice): `mode` is "off", "player" or
    // "spotify" (Model.coverArtSettings), and nothing else; it sets the
    // entry's showArtwork and artworkHosts to that fixed pair (a host never
    // comes from the caller) and keeps every other key. The replies are
    // saveLook's. Downloads stay in the helper, with its checks. Nothing
    // here can unlock.
    function setCoverArt(mode: string): string {
      var change = Model.coverArtSettings(String(mode))
      if (!change || String(mode) !== mode)
        return "invalid: mode must be one of " + Model.COVER_ART_MODES.join(", ")
      if (root.currentlyLocked())
        return "locked"
      var base = root.writableEntry()
      if (typeof base === "string")
        return base
      var next = {}
      for (var key in base)
        if (key !== "id")
          next[key] = base[key]
      next.showArtwork = change.showArtwork
      next.artworkHosts = change.artworkHosts.slice()
      return root.writeEntry(next)
    }

    // An id that isn't there answers "unchanged"; the saved look keeps
    // working, without its link.
    function deletePreset(presetId: string): string {
      var problem = Layout.userPresetIdError(presetId)
      if (problem)
        return "invalid: " + problem
      if (root.currentlyLocked())
        return "locked"
      var base = root.writableEntry()
      if (typeof base === "string")
        return base
      var change = Layout.deletingPreset(base, presetId)
      return change.error || root.writeEntry(change.entry)
    }
  }
}
