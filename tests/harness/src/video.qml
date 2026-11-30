// Video shell: a video background's switching on the real LockView, with
// clips the harness generated (never a user's file). The renderer here is
// software, so the tests set `gpuRendering` to reach the GPU path. Cases:
// what loads the clip (motion, a clip, GPU, the source), the poster shown
// until the first frame, what pauses the player (blanked, reduced motion,
// hidden, on battery with and without pauseOnBattery), giving up after an
// error or a stall (once, poster back, never again for that view) and a
// hidden preview trying again. Written into a temporary app by the harness.
import QtQuick
import QtMultimedia
import Quickshell
import qs.Commons as Commons
import "Layout.js" as Layout

ShellRoot {
  id: shellRoot
  property string label: ""
  property int caseAt: 0
  property int phase: 0
  property int failures: 0
  property string lastFailure: ""
  property var saved: null
  readonly property string clip: Quickshell.env("FOAMY_VIDEO_CLIP")
  readonly property string corrupt: Quickshell.env("FOAMY_VIDEO_CORRUPT")
  readonly property string poster: Qt.resolvedUrl("wallpaper.svg").toString().replace("file://", "")

  FloatingWindow {
    visible: true
    implicitWidth: 960
    implicitHeight: 540
    color: "black"
    LockView {
      id: view
      width: 960
      height: 540
      userName: "foamy"
      backgroundPath: shellRoot.poster
      fingerprintConfigured: true
      gpuRendering: true
      onBattery: false
      onVideoFailed: function (reason) {
        shellRoot.failures++
        shellRoot.lastFailure = reason
      }
    }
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
  function fail(message) {
    console.error("VIDEO_FAIL [" + label + "] " + message)
    step.running = false
    Qt.exit(1)
  }
  function expect(condition, message) {
    if (!condition)
      fail(message)
  }
  function look(background) {
    var parsed = Layout.parseLook({
      background: background
    })
    if (!parsed.valid)
      fail("invalid look: " + parsed.error)
    return parsed.look
  }
  function player() {
    return findNamed(view, "videoBackdrop")
  }
  function loaded() {
    return player() !== null
  }
  // The player's state for a message: its name, or "unloaded" without one.
  function stateOf(item) {
    if (!item)
      return "unloaded"
    var state = item.playbackState
    return state === MediaPlayer.PlayingState ? "playing" : state === MediaPlayer.PausedState ? "paused" : state === MediaPlayer.StoppedState ? "stopped" : String(state)
  }
  function wallpaper() {
    return findNamed(view, "lockWallpaper")
  }
  function playLook(extra) {
    var background = {
      source: "picture",
      path: "/videos/loop.mp4",
      motion: "play"
    }
    for (var key in extra || {})
      background[key] = extra[key]
    return look(background)
  }
  // Before the first frame only the poster may draw: the clip's item stays
  // hidden, so the screen never shows an empty (black) video.
  function expectPosterOnly() {
    expect(!player().visible && wallpaper().visible && !view.videoShown, "before the first frame the poster shows and the clip draws nothing")
  }
  function reset() {
    view.videoPath = ""
    view.look = Layout.defaults()
    view.displayAwake = true
    view.visible = true
    view.onBattery = false
    view.gpuRendering = true
    view.loadBackground = true
    view.videoGaveUp = false
    Commons.Style.reduceMotion = false
    failures = 0
    lastFailure = ""
  }

  // Each case: phases 0, 1, … one step apart; next() moves to the next case.
  property var cases: [
    {
      name: "what loads the clip",
      run: function (p) {
        if (p === 0) {
          reset()
          view.look = look({
            source: "picture",
            path: "/videos/loop.mp4"
          })
          view.videoPath = clip
          return false
        }
        if (p === 1) {
          expect(!loaded() && !view.videoWanted, "still: no clip loaded")
          view.look = playLook()
          view.videoPath = ""
          return false
        }
        if (p === 2) {
          expect(!loaded(), "play without a clip: nothing loaded")
          view.videoPath = clip
          view.gpuRendering = false
          return false
        }
        if (p === 3) {
          expect(!loaded(), "play under the software renderer: nothing loaded")
          view.gpuRendering = true
          view.look = look({
            source: "theme",
            motion: "play"
          })
          return false
        }
        if (p === 4) {
          expect(!loaded(), "play on a theme colour: nothing loaded")
          view.look = look({
            source: "omarchy",
            motion: "play"
          })
          return false
        }
        if (p === 5) {
          expect(loaded() && view.videoPlaying, "an Omarchy video wallpaper plays")
          view.loadBackground = false
          return false
        }
        expect(!loaded(), "a view that doesn't load its background loads no clip")
        return true
      }
    },
    {
      name: "poster first, then the clip",
      run: function (p) {
        if (p === 0) {
          reset()
          view.look = playLook()
          view.videoPath = clip
          // The loader is synchronous: the clip's item exists at once, and
          // no frame can have arrived yet.
          expect(loaded(), "the clip loads")
          expectPosterOnly()
          return false
        }
        if (p === 1)
          expect(wallpaper().source.toString() !== "", "the poster is set")
        // Up to a few steps for the first frame.
        expect(loaded(), "still loaded (failures " + failures + ": " + lastFailure + ")")
        if (!player().frameSeen) {
          expectPosterOnly()
          if (p < 16)
            return false
        }
        expect(player().frameSeen, "a frame arrived from the clip (offscreen software playback)")
        expect(view.videoShown && !wallpaper().visible && player().visible, "the clip covers the poster once it has a frame")
        expect(player().playing, "it plays")
        return true
      }
    },
    {
      name: "blurred clip gates MultiEffect under software rendering",
      run: function (p) {
        if (p === 0) {
          view.look = playLook({
            blur: 0.5
          })
          expect(loaded() && player().blur === 0.5, "the clip keeps playing with the look's blur")
          return false
        }
        if (!player().frameSeen && p < 16)
          return false
        var out = findNamed(player(), "videoOutput")
        expect(player().frameSeen && out !== null, "blurred clip has videoOutput and a frame")
        expect(view.GraphicsInfo.api !== GraphicsInfo.Software || !out.layer.enabled, "videoOutput must not enable its MultiEffect blur layer under software rendering")
        view.look = playLook()
        return true
      }
    },
    {
      name: "what pauses it",
      run: function (p) {
        var item = player()
        if (p === 0) {
          expect(item && item.playing, "playing at the start")
          view.displayAwake = false
          return false
        }
        if (p === 1) {
          expect(loaded() && item && !item.playing && !view.videoPlaying, "blanked: paused, still loaded")
          saved = item.frames
          return false
        }
        if (p === 2) {
          expect(item && item.frames - saved <= 1, "no new frames while paused: " + (item ? item.frames - saved : "unloaded"))
          expect(view.videoShown, "the last frame stays")
          view.displayAwake = true
          return false
        }
        // From here each step reads the player itself one step after the
        // change: the input alone would pass with a player that ignores it.
        if (p === 3) {
          expect(item && item.playing && item.playbackState === MediaPlayer.PlayingState, "awake: the player plays again (" + stateOf(item) + ")")
          Commons.Style.reduceMotion = true
          return false
        }
        if (p === 4) {
          expect(loaded() && view.videoShown, "reduced motion: the clip stays loaded with its last frame")
          expect(item && !item.playing && item.playbackState === MediaPlayer.PausedState, "reduced motion: the player is paused (" + stateOf(item) + ")")
          Commons.Style.reduceMotion = false
          return false
        }
        if (p === 5) {
          expect(item && item.playing && item.playbackState === MediaPlayer.PlayingState, "reduced motion off: the player plays again (" + stateOf(item) + ")")
          view.visible = false
          return false
        }
        if (p === 6) {
          expect(item && !item.playing && item.playbackState === MediaPlayer.PausedState, "hidden: the player is paused (" + stateOf(item) + ")")
          view.visible = true
          view.onBattery = true
          return false
        }
        if (p === 7) {
          expect(item && !item.playing && item.playbackState === MediaPlayer.PausedState, "on battery: the player is paused, pauseOnBattery by default (" + stateOf(item) + ")")
          view.look = playLook({
            pauseOnBattery: false
          })
          return false
        }
        if (p === 8) {
          expect(player() && player().playing && player().playbackState === MediaPlayer.PlayingState, "on battery with pauseOnBattery false: the player plays (" + stateOf(player()) + ")")
          view.onBattery = false
          view.look = playLook({
            motion: "still"
          })
          return false
        }
        expect(!loaded(), "back to still: the clip is unloaded")
        return true
      }
    },
    {
      name: "an error gives up for good",
      run: function (p) {
        if (p === 0) {
          reset()
          view.look = playLook()
          view.videoPath = corrupt
          return false
        }
        if (failures === 0 && p < 12)
          return false
        expect(failures === 1 && lastFailure === "error", "one failure, an error: " + failures + " " + lastFailure)
        expect(view.videoGaveUp && !loaded(), "gave up: unloaded")
        expect(wallpaper().visible, "the poster is back")
        if (p < 14)
          return false
        view.videoPath = clip
        if (p < 16)
          return false
        expect(!loaded() && failures === 1, "no second try in the same lock")
        return true
      }
    },
    {
      name: "a stall gives up",
      run: function (p) {
        if (p === 0) {
          reset()
          view.look = playLook()
          view.videoPath = clip
          return false
        }
        if (p === 1) {
          expect(loaded(), "loaded")
          player().stallMs = 0
          return false
        }
        if (failures === 0 && p < 8)
          return false
        expect(failures === 1 && lastFailure === "stall", "a stall: " + failures + " " + lastFailure)
        expect(!loaded() && view.videoFailure === "stall", "unloaded after the stall")
        return true
      }
    },
    {
      name: "a hidden preview tries again",
      run: function (p) {
        if (p === 0) {
          expect(view.videoGaveUp, "still given up")
          view.loadBackground = false
          return false
        }
        if (p === 1) {
          expect(!view.videoGaveUp && view.videoFailure === "", "hidden: reset")
          view.loadBackground = true
          return false
        }
        expect(loaded(), "shown again: the clip loads")
        return true
      }
    }
  ]

  Timer {
    id: step
    interval: 250
    repeat: true
    running: true
    onTriggered: {
      if (shellRoot.caseAt >= shellRoot.cases.length) {
        running = false
        console.log("VIDEO_PASS " + shellRoot.cases.length + " cases")
        Qt.exit(0)
        return
      }
      var current = shellRoot.cases[shellRoot.caseAt]
      shellRoot.label = current.name
      if (current.run(shellRoot.phase)) {
        console.log("video ok: " + current.name)
        shellRoot.caseAt++
        shellRoot.phase = 0
      } else {
        shellRoot.phase++
      }
    }
  }
}
