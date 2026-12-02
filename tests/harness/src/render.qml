// Render shell: the real LockView with synthetic data, stepped through wide,
// narrow, failure, busy, fallback and right-to-left states; each state is
// captured to capture-N.png. Written into a temporary app by the harness,
// once per language; only the first run also draws the animations' still
// frames (render.rs puts "yes" or "no" for __STILLS__).
import QtQuick
import QtTest
import Quickshell
import "fixtures" as Fixture
import "elements" as Elements
import "kit"
import "Layout.js" as Layout

ShellRoot {
  id: shell
  readonly property bool drawStills: "__STILLS__" === "yes"
  readonly property string missingArtwork: Qt.resolvedUrl("missing-thumbnail.png").toString().replace("file://", "")
  // Every path the view reported as broken artwork: Service drops each
  // one from its artwork cache.
  property var failedArtwork: []

  property bool failed: false
  // Log the failure and end the run.
  function fail(message) {
    failed = true
    console.error("RENDER_FAIL: " + message)
    Qt.exit(1)
    throw new Error(message)
  }
  // A grab's callback whose errors fail the run (an error thrown there is
  // reported nowhere and would leave the run to time out).
  function reported(callback) {
    return function (result) {
      try {
        callback(result)
      } catch (error) {
        if (!shell.failed)
          shell.fail(String(error))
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
  // A shown item under `item` whose text is `text` (the field's placeholder
  // line has no objectName).
  function visibleText(item, text) {
    if (!item.visible)
      return null
    if (item.text === text)
      return item
    for (var i = 0; i < item.children.length; i++) {
      var found = visibleText(item.children[i], text)
      if (found)
        return found
    }
    return null
  }
  // Every pending positioner layout, children first (see styles.qml).
  function polishAll(item) {
    for (var i = 0; i < item.children.length; i++)
      polishAll(item.children[i])
    item.ensurePolished()
  }

  FloatingWindow {
    id: window
    visible: true
    implicitWidth: 1920
    implicitHeight: 1080
    color: "#182638"
    LockView {
      id: view
      width: 1920
      height: 1080
      userName: "foamy"
      userDisplayName: "Foamy User"
      avatarPath: ""
      backgroundPath: Qt.resolvedUrl("wallpaper.svg").toString().replace("file://", "")
      activePlayer: player
      artworkPath: Qt.resolvedUrl("artwork.png").toString().replace("file://", "")
      fingerprintConfigured: true
      onPasswordTextEdited: function (value) {
        passwordText = value
      }
      onClearFailureRequested: failureMessage = ""
      onArtworkFailed: function (path) {
        shell.failedArtwork = shell.failedArtwork.concat([path])
      }
    }
    // The preview overlay's banner (Service.qml), shown over the last state.
    Elements.PreviewBanner {
      id: banner
      parent: view
      z: 100
      visible: false
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      anchors.topMargin: FoamyStyle.gap * 3
      maximumWidth: view.width - FoamyStyle.gap * 4
    }
    QtObject {
      id: player
      property string trackTitle: "Evening Light"
      property string trackArtist: "Sample Artist"
      property string trackArtUrl: "https://must-not-be-fetched.invalid/original.png"
      property bool isPlaying: true
      property bool canGoPrevious: true
      property bool canGoNext: true
      property bool canTogglePlaying: true
      property bool canPlay: true
      property bool canPause: true
      // What reached the player, in order.
      property var calls: []
      function previous() {
        calls = calls.concat(["previous"])
      }
      function next() {
        calls = calls.concat(["next"])
      }
      function togglePlaying() {
        calls = calls.concat(["togglePlaying"])
      }
    }
    TestEvent {
      id: ev
    }
    // Takes the keys before the media click, so the click must give them
    // back to the field.
    Item {
      id: elsewhere
    }
    // Every animation's still frame (the software renderer paints it once,
    // with no shader): the backdrop alone, each twice (the second after
    // switching away and back) for render.rs to compare byte for byte.
    // Each one is grabbed once it is painted, polled every 50 ms for at
    // most 10 s.
    Timer {
      id: stills
      property int index: -1
      property double since: 0
      readonly property int count: Layout.DRAWN_SOURCES.length
      interval: 50
      repeat: true
      function next() {
        index++
        if (index >= 2 * count) {
          console.log("PASS: every animation's still frame: " + Layout.DRAWN_SOURCES.join(", "))
          Qt.quit()
          return
        }
        view.width = 1920
        view.height = 1080
        view.rightToLeft = false
        view.passwordText = ""
        // The second pass comes back to each from another animation.
        if (index >= count)
          view.look = Layout.parseLook({
            preset: "foamy",
            background: {
              source: Layout.DRAWN_SOURCES[(index + 1) % count]
            }
          }).look
        view.look = Layout.parseLook({
          preset: "foamy",
          background: {
            source: Layout.DRAWN_SOURCES[index % count]
          }
        }).look
        since = Date.now()
        restart()
      }
      // Each Canvas of the still has painted the current scene.
      function canvasesPainted(still) {
        for (var i = 0; i < still.children.length; i++) {
          var canvas = still.children[i]
          if (canvas.want !== undefined && (!canvas.available || canvas.done !== canvas.want))
            return false
        }
        return true
      }
      onTriggered: {
        var name = Layout.DRAWN_SOURCES[index % count]
        var backdrop = shell.findNamed(view, "backdrop")
        var painted = shell.findNamed(backdrop, "backdropStill")
        var shader = shell.findNamed(backdrop, "backdropShader")
        if (!backdrop.visible || backdrop.source !== name || backdrop.moving || backdrop.phase !== backdrop.stillPhase || !painted || painted.status !== Loader.Ready || !shader || shader.active || !canvasesPainted(painted.item)) {
          if (Date.now() - since < 10000)
            return
          running = false
          shell.fail("The " + name + " still frame isn't painted: " + JSON.stringify([backdrop.visible, backdrop.source, backdrop.moving, backdrop.phase, backdrop.stillPhase, painted && painted.status, shader && shader.active, painted && painted.item && canvasesPainted(painted.item)]))
        }
        running = false
        var file = "capture-animation-" + name + (index >= count ? "-again" : "") + ".png"
        if (!backdrop.grabToImage(shell.reported(function (shot) {
          if (!shot.saveToFile(Qt.resolvedUrl(file).toString().replace("file://", "")))
            shell.fail("Screenshot save failed")
          stills.next()
        })))
          shell.fail("Screenshot capture failed")
      }
    }
    // One state per capture. A state is checked and grabbed once the view
    // has settled for it: its geometry check has run and the artwork image
    // has finished loading (or failing). Polled every 50 ms, at most 10 s.
    Timer {
      id: step
      property int index: 0
      property double since: Date.now()
      interval: 50
      repeat: true
      running: true
      function settled() {
        if (view.geometryPending)
          return false
        var status = shell.findNamed(view, "artworkImage").status
        if (index < 2 || index === 8)
          return status === Image.Ready
        if (index === 5)
          return status === Image.Error
        if (index === 4 || index === 6 || index === 7)
          return status === Image.Null
        return true
      }
      onTriggered: {
        var findNamed = shell.findNamed
        shell.polishAll(view)
        if (!settled()) {
          if (Date.now() - since < 10000)
            return
          running = false
          shell.fail("State " + index + " never settled: geometry pending " + view.geometryPending + ", artwork status " + findNamed(view, "artworkImage").status)
        }
        running = false
        if (index === 0) {
          var dropped = [Qt.Key_A, Qt.Key_0, Qt.Key_Space, Qt.Key_Return, Qt.Key_Enter, Qt.Key_Escape]
          for (var k = 0; k < dropped.length; k++)
            if (!view.dropsAutoRepeat(dropped[k]))
              shell.fail("Unsafe auto-repeat key")
          if (view.dropsAutoRepeat(Qt.Key_Backspace) || view.dropsAutoRepeat(Qt.Key_Delete))
            shell.fail("Repeated deletion must remain available")
        }
        var artImage = findNamed(view, "artworkImage")
        var fallback = findNamed(view, "artworkFallback")
        if (index < 2 && (artImage.status !== Image.Ready || fallback.visible))
          shell.fail("Validated artwork was not displayed")
        if (index >= 4 && index < 8 && (!fallback.visible || artImage.visible))
          shell.fail("Artwork icon fallback was not displayed")
        if (String(artImage.source).indexOf("https:") === 0)
          shell.fail("Original artwork URL reached the view")
        // A thumbnail that fails to load is reported once, by its path.
        if (index === 5 && JSON.stringify(shell.failedArtwork) !== JSON.stringify([shell.missingArtwork]))
          shell.fail("The broken artwork wasn't reported: " + JSON.stringify(shell.failedArtwork))
        // What the field says after a failed attempt, and while checking.
        var field = findNamed(view, "inputField")
        if (index === 2) {
          var failed = FoamyI18n.t("Authentication failed (%1)", FoamyI18n.number(1))
          if (!shell.visibleText(field, failed))
            shell.fail("The field doesn't show " + JSON.stringify(failed))
          console.log("PASS: failure reads " + JSON.stringify(failed))
        }
        if (index === 3) {
          var checking = FoamyI18n.t("Checking…")
          if (!shell.visibleText(field, checking))
            shell.fail("The field doesn't show " + JSON.stringify(checking))
          console.log("PASS: busy reads " + JSON.stringify(checking))
        }
        // A translated unlock hint may be wider than the pill, never cut off.
        var hint = findNamed(view, "unlockHint")
        var hintText = findNamed(view, "unlockHintText")
        if (hint.visible) {
          var hintStart = hint.mapToItem(view, 0, 0).x
          if (hintText.truncated || hintStart < 0 || hintStart + hint.width > view.width || hint.width > view.contentWidth)
            shell.fail("Unlock hint does not fit: " + hintText.text + " (" + hint.width + " of " + view.contentWidth + ")")
          for (var clipper = hint.parent; clipper && clipper !== view; clipper = clipper.parent) {
            var inside = hint.mapToItem(clipper, 0, 0)
            if (clipper.clip && (inside.x < 0 || inside.y < 0 || inside.x + hint.width > clipper.width || inside.y + hint.height > clipper.height))
              shell.fail("Unlock hint is clipped by " + clipper + ": " + hintText.text)
          }
          // The preview overlay turns it off (it isn't a lock).
          view.showUnlockHint = false
          if (hint.visible)
            shell.fail("showUnlockHint: false leaves the unlock hint")
          view.showUnlockHint = true
          if (!hint.visible)
            shell.fail("the unlock hint didn't come back")
        }
        if (!view.grabToImage(shell.reported(function (result) {
          if (!result.saveToFile(Qt.resolvedUrl("capture-" + step.index + ".png").toString().replace("file://", "")))
            shell.fail("Screenshot save failed")
          if (step.index === 0) {
            var artBox = findNamed(view, "albumArt")
            var artAt = artBox.mapToItem(view, 0, 0)
            console.log("RENDER_ART " + Math.round(artAt.x + 8) + " " + Math.round(artAt.y + 8) + " " + Math.round(artBox.width - 16) + " " + Math.round(artBox.height - 16))
            if (!result.saveToFile(Qt.resolvedUrl("capture-0.ppm").toString().replace("file://", "")))
              shell.fail("PPM save failed")
          }
          step.index++
          if (step.index === 1) {
            // A click on the next button reaches the player and gives the
            // keys back to the field; a button the player can't use does
            // nothing.
            var input = findNamed(view, "passwordInput")
            var nextButton = findNamed(view, "mediaControls").children[2]
            var click = function () {
              var point = nextButton.mapToItem(window.contentItem, nextButton.width / 2, nextButton.height / 2)
              ev.mouseMove(window.contentItem, point.x, point.y, -1, Qt.NoButton, Qt.NoModifier)
              ev.mouseClick(window.contentItem, point.x, point.y, Qt.LeftButton, Qt.NoModifier, -1)
            }
            elsewhere.forceActiveFocus()
            if (input.activeFocus)
              shell.fail("The field kept the keys after another item took them")
            click()
            if (JSON.stringify(player.calls) !== JSON.stringify(["next"]))
              shell.fail("A click on next didn't reach the player: " + JSON.stringify(player.calls))
            if (!input.activeFocus)
              shell.fail("A media click didn't give the keys back to the field")
            player.canGoNext = false
            click()
            if (JSON.stringify(player.calls) !== JSON.stringify(["next"]))
              shell.fail("next ran although the player can't go next: " + JSON.stringify(player.calls))
            player.canGoNext = true
            // The pointer leaves, so no capture shows a hovered button.
            ev.mouseMove(window.contentItem, 1, 1, -1, Qt.NoButton, Qt.NoModifier)
            view.width = 800
            view.height = 1000
            view.passwordText = "example"
          } else if (step.index === 2) {
            view.width = 1280
            view.height = 720
            view.timeFormat = "12h"
            view.passwordText = ""
            // As Service does after the first failed attempt.
            view.failedAttempts = 1
            view.failureMessage = "Authentication failed (1)"
            view.fingerprintConfigured = false
            view.activePlayer = null
            Fixture.Networking.connectivity = Fixture.Networking.None
          } else if (step.index === 3) {
            view.showUserInfo = false
            view.failedAttempts = 0
            view.failureMessage = ""
            view.authenticatingPassword = true
            Fixture.Power.displayDevice = null
          } else if (step.index === 4) {
            view.width = 1920
            view.height = 1080
            view.activePlayer = player
            view.showUserInfo = true
            view.authenticatingPassword = false
            view.artworkPath = ""
          } else if (step.index === 5) {
            view.width = 800
            view.height = 1000
            view.artworkPath = shell.missingArtwork
          } else if (step.index === 6) {
            view.width = 1920
            view.height = 1080
            view.artworkPath = ""
            view.passwordText = ""
            view.fingerprintConfigured = true
            view.fingerprintUnavailable = true
          } else if (step.index === 7) {
            view.width = 800
            view.height = 1000
            view.passwordText = "example"
            view.backgroundPath = ""
          } else if (step.index === 8) {
            // Right-to-left: the layout mirrors, transport controls do not.
            view.width = 1920
            view.height = 1080
            view.rightToLeft = true
            view.passwordText = "example"
            view.fingerprintUnavailable = false
            view.backgroundPath = Qt.resolvedUrl("wallpaper.svg").toString().replace("file://", "")
            view.artworkPath = Qt.resolvedUrl("artwork.png").toString().replace("file://", "")
          } else {
            var media = findNamed(view, "mediaRow")
            var footer = findNamed(view, "statusFooter")
            var controls = findNamed(view, "mediaControls")
            if (media.x < view.width / 2 || footer.x > view.width / 2)
              shell.fail("Right-to-left layout was not mirrored")
            if (controls.children[0].x > controls.children[2].x)
              shell.fail("Media transport order must not mirror")
            // The submit arrow mirrors around its own centre and stays inside the field.
            var arrow = findNamed(view, "submitArrow")
            var start = arrow.mapToItem(field, 0, arrow.height / 2)
            var end = arrow.mapToItem(field, arrow.width, arrow.height / 2)
            if (!(start.x > end.x))
              shell.fail("Submit arrow is not mirrored in right-to-left")
            if (end.x < 0 || start.x > field.width || start.y < 0 || start.y > field.height)
              shell.fail("Submit arrow left the password field: " + end.x + ".." + start.x + " of " + field.width)
            if (end.x > field.width / 2)
              shell.fail("Submit arrow should sit at the leading (left) edge in right-to-left")
            if (shell.failedArtwork.length !== 1)
              shell.fail("Broken artwork reported again: " + JSON.stringify(shell.failedArtwork))
            console.log("PASS: right-to-left mirroring with fixed transport order")
            console.log("PASS: wide/narrow artwork, empty/error icon fallback, broken artwork reported, media click, failure, busy")
            // The preview banner reads in the shell's language: its title whole
            // on one line, the hint drawn, both inside the screen.
            banner.visible = true
            var title = banner.title, bannerHint = banner.hint
            if (title.text === "" || title.text !== FoamyI18n.t("Preview") || bannerHint.text === "")
              shell.fail("The preview banner has no text: " + JSON.stringify([title.text, bannerHint.text]))
            if (title.truncated || !(title.paintedWidth > 0) || title.width < Math.ceil(title.implicitWidth) - 1 || bannerHint.truncated || !(bannerHint.paintedWidth > 0) || !(bannerHint.width > 0))
              shell.fail("The preview banner's text isn't drawn: " + JSON.stringify([banner.width, title.width, title.implicitWidth, title.paintedWidth, bannerHint.width]))
            var bannerAt = banner.mapToItem(view, 0, 0)
            if (bannerAt.x < 0 || bannerAt.x + banner.width > view.width || banner.height < title.height + bannerHint.height)
              shell.fail("The preview banner doesn't fit: " + bannerAt.x + " " + banner.width + "x" + banner.height)
            if (!view.grabToImage(shell.reported(function (shot) {
              if (!shot.saveToFile(Qt.resolvedUrl("capture-banner.png").toString().replace("file://", "")))
                shell.fail("Screenshot save failed")
              console.log("PASS: preview banner reads " + JSON.stringify(title.text) + " " + JSON.stringify(bannerHint.text))
              banner.visible = false
              if (shell.drawStills)
                stills.next()
              else
                Qt.quit()
            })))
              shell.fail("Screenshot capture failed")
            return
          }
          step.since = Date.now()
          step.start()
        })))
          shell.fail("Screenshot capture failed")
      }
    }
  }
}
