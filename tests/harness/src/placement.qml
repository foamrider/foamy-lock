// Placement shell: the free-placement keys (scale, opacity, offset, glass,
// screens, align) on one view, case by case: what the geometry check reports, that
// decorations keep fitting the un-offset zones, that offsets mirror and that
// `latchFallback: false` only reports; late weather and status readings
// re-run the check, the status sources exist only while an item needs
// them, and a reading stays while the display sleeps. Shapes: zone shapes
// keep to the un-offset zones, module shapes follow their modules (offset,
// scale, late media, a title that widens the pill, primary-only), mirror,
// never move the geometry check, and an absorbing zero-padding box is the
// module's own surface: the harness compares the two grabs
// (PLACEMENT_PIXELS) pixel for pixel.
// Written into a temporary app by the harness.
import QtQuick
import Quickshell
import "fixtures" as Fixture
import "Layout.js" as Layout

ShellRoot {
  id: shellRoot
  property int fellBack: 0
  property string label: ""
  property int caseAt: 0
  property int phase: 0
  // One case's saved values between its phases.
  property var saved: null
  readonly property var elementNames: ({
      date: "dateLabel",
      clock: "clockLabel",
      account: "identityBlock",
      password: "inputField",
      media: "mediaRow",
      status: "statusFooter",
      calendar: "calendarBlock",
      weather: "weatherBlock"
    })
  readonly property var sampleWeather: ({
      temperature: 6,
      unit: "C",
      code: "lightrain",
      condition: "Light rain",
      high: 10,
      low: 2,
      location: "Bergen",
      updatedAtMs: 1
    })
  function sources() {
    return [Fixture.Sources.volumeSources, Fixture.Sources.bluetoothSources, Fixture.Sources.keyboardSources].join(",")
  }

  FloatingWindow {
    visible: true
    implicitWidth: 1920
    implicitHeight: 1080
    color: "black"
    LockView {
      id: view
      width: 1920
      height: 1080
      userName: "foamy"
      userDisplayName: "Foamy User"
      backgroundPath: Qt.resolvedUrl("wallpaper.svg").toString().replace("file://", "")
      activePlayer: player
      artworkPath: Qt.resolvedUrl("artwork.svg").toString().replace("file://", "")
      fingerprintConfigured: true
      avatarPath: Qt.resolvedUrl("artwork.svg").toString().replace("file://", "")
      latchFallback: false
      onPasswordTextEdited: function (value) {
        passwordText = value
      }
      onLayoutFellBack: shellRoot.fellBack++
    }
  }
  QtObject {
    id: player
    property string trackTitle: "Evening Light"
    property string trackArtist: "Sample Artist"
    property bool isPlaying: true
    property bool canGoPrevious: true
    property bool canGoNext: true
    property bool canTogglePlaying: true
    property bool canPlay: true
    property bool canPause: true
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
    console.error("PLACEMENT_FAIL [" + label + "] " + message)
    step.running = false
    Qt.exit(1)
  }
  function look(entry) {
    var parsed = Layout.parseLook(entry)
    if (!parsed.valid)
      fail("invalid look " + JSON.stringify(entry) + ": " + parsed.error)
    return parsed.look
  }
  function near(a, b) {
    return Math.abs(a - b) <= 1
  }
  function exact(a, b) {
    return Math.abs(a - b) < 1e-6
  }
  // Two colours within a step of 8 bits (colours keep finer components).
  function sameColor(a, b) {
    return Math.abs(a.r - b.r) <= 1 / 255 && Math.abs(a.g - b.g) <= 1 / 255 && Math.abs(a.b - b.b) <= 1 / 255 && Math.abs(a.a - b.a) <= 1 / 255
  }
  // The shapes drawn, in drawing order.
  function surfaces() {
    return findNamed(view, "decoration").surfaces
  }
  // A box around one module: Lock Studio's "Wrap in a shape", padded.
  function around(name, pad, color) {
    return {
      kind: "box",
      wrap: {
        modules: [name]
      },
      pad: {
        x: pad,
        y: pad
      },
      radius: "auto",
      fill: {
        color: color || "surface",
        opacity: 1
      },
      absorb: true
    }
  }
  // The single shape drawn is `rect` grown by `pad` on every side, exactly.
  function expectAround(rect, pad, what) {
    var all = surfaces()
    if (all.length !== 1)
      return fail(what + ": " + all.length + " shapes drawn: " + JSON.stringify(all))
    var s = all[0]
    if (!exact(s.x, rect.x - pad) || !exact(s.y, rect.y - pad) || !exact(s.width, rect.width + 2 * pad) || !exact(s.height, rect.height + 2 * pad))
      fail(what + ": the shape " + JSON.stringify(s) + " isn't around " + JSON.stringify(rect) + " by " + pad)
  }
  // Grab the view into the app's directory, as PPM, for the harness.
  function grab(name) {
    var file = Qt.resolvedUrl(name + ".ppm").toString().replace("file://", "")
    if (!view.grabToImage(function (result) {
      if (!result.saveToFile(file))
        fail("saving " + file)
    }))
      fail("grab " + name)
  }
  // Every pending positioner layout, children first (see styles.qml).
  function polishAll(item) {
    for (var i = 0; i < item.children.length; i++)
      polishAll(item.children[i])
    item.ensurePolished()
  }
  // What turns the disc: the endless rotation of its cover.
  function discAnimator(media) {
    for (var i = 0; i < media.data.length; i++) {
      var turn = media.data[i]
      // An endless animation (loops -1, Animation.Infinite) of the cover.
      if (turn.target && turn.target.objectName === "albumArt" && turn.loops < 0)
        return turn
    }
    fail("the disc has no rotation")
    return {}
  }
  // A shown item under `item` whose text is `text`.
  function visibleText(item, text) {
    if (!item || !item.visible)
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
  function sameRect(a, b) {
    return near(a.x, b.x) && near(a.y, b.y) && near(a.width, b.width) && near(a.height, b.height)
  }
  function expectProblem(code) {
    var problem = view.geometryProblem()
    if (problem !== code)
      fail("expected " + JSON.stringify(code) + ", got " + JSON.stringify(problem))
    if (view.geometryProblemCode !== code)
      fail("geometryProblemCode is " + JSON.stringify(view.geometryProblemCode))
    if (view.fallbackPreset !== "" || shellRoot.fellBack !== 0)
      fail("fell back while only reporting: " + view.fallbackPreset)
  }

  // Each case: a name, the view's state, and one or more phases. A phase
  // sets the view up (`apply`), and a later tick checks it (`check`), once
  // the view's geometry check has run for what the phase changed (and its
  // optional `ready` condition holds).
  readonly property var cases: [
    {
      name: "scale, opacity and glass reach the element",
      phases: [
        // The same look at scale 1: the sizes the factors apply to.
        {
          apply: function () {
            view.look = look({
              layout: {
                password: {
                  style: "box"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var clock = findNamed(view, "clockLabel")
            shellRoot.saved = {
              uiScale: clock.uiScale,
              clockWidth: clock.width,
              fieldHeight: findNamed(view, "inputField").height
            }
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                clock: {
                  scale: 1.5,
                  opacity: 0.5
                },
                password: {
                  scale: 1.2,
                  glass: 0.5,
                  style: "box"
                },
                media: {
                  glass: 0.3
                },
                status: {
                  opacity: 0.4
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var clock = findNamed(view, "clockLabel"), field = findNamed(view, "inputField")
            var media = findNamed(view, "mediaRow"), status = findNamed(view, "statusFooter")
            var base = shellRoot.saved
            if (Math.abs(clock.uiScale - base.uiScale * 1.5) > 0.001 || clock.opacity !== 0.5)
              fail("clock scale/opacity " + [clock.uiScale, clock.opacity] + " from " + base.uiScale)
            // The centre column grows with the element (1920 px leaves room:
            // the clamp to the screen has a case of its own).
            if (!near(clock.width, base.clockWidth * 1.5))
              fail("the clock's column didn't grow: " + clock.width + " from " + base.clockWidth)
            if (!near(field.height, base.fieldHeight * 1.2))
              fail("field height " + field.height + " from " + base.fieldHeight)
            if (status.opacity !== 0.4)
              fail("status opacity " + status.opacity)
            if (!near(media.color.a * 1000, view.glassAt(0.3).a * 1000) || !(media.color.a < view.glass.a))
              fail("media glass " + media.color.a + " vs " + view.glass.a)
            if (!near(field.color.a * 1000, view.glassAt(0.5).a * 1000))
              fail("field glass " + field.color.a)
          }
        }
      ]
    },
    {
      name: "the field's width, height, text size, arrow, mask and hint",
      phases: [
        {
          apply: function () {
            view.look = look({
              layout: {
                password: {
                  style: "box"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var field = findNamed(view, "inputField")
            if (!findNamed(field, "boxDivider").visible || !findNamed(field, "submitArrow").visible)
              fail("the box draws its arrow segment by default")
            if (findNamed(field, "passwordInput").passwordCharacter !== "\u25cf")
              fail("the default mask " + findNamed(field, "passwordInput").passwordCharacter)
            var hint = findNamed(field, "unlockHintText")
            if (!sameColor(hint.color, view.foreground))
              fail("the default hint " + hint.color)
            // The box at its defaults: what the factors below apply to.
            shellRoot.saved = {
              w: field.width,
              h: field.height,
              hint: hint.font.pixelSize,
              limit: findNamed(field, "unlockHint").limit
            }
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                password: {
                  style: "box",
                  width: 1.3,
                  height: 1.2,
                  textSize: 0.85,
                  submit: false,
                  mask: "square",
                  hint: "muted"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var field = findNamed(view, "inputField"), base = shellRoot.saved
            if (!near(field.width, Math.min(base.w * 1.3, view.contentWidthAt(view.uiScale))) || !near(field.height, base.h * 1.2))
              fail("the box's factors " + [field.width, field.height] + " from " + [base.w, base.h])
            if (!sameRect(view.elementRects.password, view.drawnRect("password")) || !near(view.elementRects.password.width, field.width))
              fail("the overlay rect doesn't follow the field " + JSON.stringify(view.elementRects.password))
            if (findNamed(field, "boxDivider").visible || findNamed(field, "submitArrow").visible)
              fail("submit false still draws the arrow segment")
            if (findNamed(field, "passwordInput").passwordCharacter !== "\u25a0")
              fail("the square mask " + findNamed(field, "passwordInput").passwordCharacter)
            var hint = findNamed(field, "unlockHintText")
            if (!near(hint.font.pixelSize, base.hint * 0.85))
              fail("the hint's text size " + hint.font.pixelSize + " from " + base.hint)
            if (!sameColor(hint.color, view.secondary) || hint.opacity !== 1)
              fail("the muted hint " + [hint.color, hint.opacity])
            // The arrow's segment is the hint's room now.
            var limit = findNamed(field, "unlockHint").limit
            if (hint.lineCount !== 1 || !(limit > base.limit))
              fail("the hint got no room: " + [hint.lineCount, limit, base.limit])
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                password: {
                  style: "card"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var field = findNamed(view, "inputField")
            shellRoot.saved = {
              h: field.height,
              pill: findNamed(field, "cardPill").height,
              greeting: findNamed(field, "cardGreeting").font.pixelSize
            }
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                password: {
                  style: "card",
                  height: 1.2,
                  textSize: 1.25
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var field = findNamed(view, "inputField"), base = shellRoot.saved
            var pill = findNamed(field, "cardPill").height
            // The inner pill takes the factor; the greeting keeps its room.
            if (!near(pill, base.pill * 1.2) || !near(field.height - pill, base.h - base.pill))
              fail("the card's height " + [field.height, pill] + " from " + [base.h, base.pill])
            if (!near(findNamed(field, "cardGreeting").font.pixelSize, base.greeting * 1.25))
              fail("the greeting's text size " + findNamed(field, "cardGreeting").font.pixelSize + " from " + base.greeting)
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                password: {
                  style: "terminal",
                  width: 1.75
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var field = findNamed(view, "inputField")
            if (field.width !== view.contentWidthAt(view.uiScale))
              fail("the widest terminal leaves the centre column: " + field.width)
          }
        }
      ]
    },
    {
      name: "align: an element's own alignment in its zone, and the field's text",
      phases: [
        {
          apply: function () {
            view.look = look({
              layout: {
                date: {
                  zone: "top-end",
                  style: "caps",
                  order: 5
                },
                clock: {
                  zone: "top-end",
                  style: "bold"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var date = findNamed(view, "dateLabel"), clock = findNamed(view, "clockLabel")
            var right = view.width - view.edgeMargin("top")
            if (!(clock.width > date.width + 20))
              fail("the case needs a clock wider than the date: " + [clock.width, date.width])
            // Without align both keep to the zone's edge, as before.
            if (!near(date.x + date.width, right) || !near(clock.x + clock.width, right) || date.alignment !== "end")
              fail("the end zone's edge " + [date.x, date.width, clock.x, clock.width, date.alignment])
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                date: {
                  zone: "top-end",
                  style: "caps",
                  order: 5,
                  align: "center"
                },
                clock: {
                  zone: "top-end",
                  style: "bold"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var date = findNamed(view, "dateLabel"), clock = findNamed(view, "clockLabel")
            var right = view.width - view.edgeMargin("top")
            // Centred on the zone's widest element, the clock; it stays at the edge.
            if (!near(date.x + date.width / 2, clock.x + clock.width / 2) || !near(clock.x + clock.width, right))
              fail("not centred on the clock: " + [date.x, date.width, clock.x, clock.width])
            if (date.alignment !== "center" || !sameRect(view.elementRects.date, view.drawnRect("date")) || !near(view.drawnRect("date").x, date.x))
              fail("the date's alignment or rect " + date.alignment + " " + JSON.stringify(view.drawnRect("date")))
            shellRoot.saved = {
              x: date.x,
              width: date.width
            }
          }
        },
        {
          apply: function () {
            view.rightToLeft = true
          },
          check: function () {
            expectProblem("")
            var date = findNamed(view, "dateLabel"), ltr = shellRoot.saved
            if (!near(date.x, view.width - ltr.x - ltr.width))
              fail("not mirrored: " + date.x + " for " + ltr.x)
          }
        },
        {
          apply: function () {
            view.rightToLeft = false
            view.look = look({
              layout: {
                date: {
                  zone: "top-end",
                  style: "caps",
                  order: 5,
                  align: "start"
                },
                clock: {
                  zone: "top-end",
                  style: "bold"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var date = findNamed(view, "dateLabel"), clock = findNamed(view, "clockLabel")
            if (!near(date.x, clock.x))
              fail("not at the zone's start: " + [date.x, clock.x])
          }
        },
        {
          // The centre column: text lines up at its start, and a narrower
          // element (the field) moves to it.
          apply: function () {
            view.look = look({
              layout: {
                date: {
                  align: "start"
                },
                password: {
                  style: "box",
                  align: "start",
                  textAlign: "end"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var date = findNamed(view, "dateLabel"), field = findNamed(view, "inputField")
            var dateColumn = view.contentWidthAt(view.elementScale("date")), fieldColumn = view.contentWidthAt(view.elementScale("password"))
            if (date.width !== dateColumn || !near(view.drawnRect("date").x, (view.width - dateColumn) / 2) || !(view.drawnRect("date").width < dateColumn))
              fail("the date at the column's start " + JSON.stringify(view.drawnRect("date")))
            if (!near(field.x, (view.width - fieldColumn) / 2) || !sameRect(view.elementRects.password, view.drawnRect("password")))
              fail("the field at the column's start " + field.x)
            // The hint ends at the editor's trailing inset, before the box's arrow segment.
            var hint = findNamed(field, "unlockHint")
            if (!near(hint.x + hint.width, field.width - field.submitWidth - field.fieldLeadingInset) || findNamed(field, "unlockHintText").horizontalAlignment !== Text.AlignRight)
              fail("the hint at the end " + [hint.x, hint.width, field.width])
            if (findNamed(field, "passwordInput").horizontalAlignment !== TextInput.AlignRight)
              fail("the typed characters at the end")
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                password: {
                  style: "dots",
                  textAlign: "start"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var field = findNamed(view, "inputField"), hint = findNamed(field, "unlockHint")
            // Without align the field stays centred; its text starts at the inset.
            if (!near(field.x, (view.width - field.width) / 2) || !near(hint.x, field.inset))
              fail("the dots' hint at the start " + [field.x, hint.x])
            if (findNamed(field, "passwordInput").horizontalAlignment !== TextInput.AlignLeft)
              fail("the dots' typed characters at the start")
          }
        }
      ]
    },
    {
      name: "align on a narrow screen: the centred corner stack",
      phases: [
        {
          apply: function () {
            view.width = 800
            view.height = 1000
            view.look = look({
              layout: {
                date: {
                  zone: "bottom-start",
                  style: "caps",
                  order: -1
                }
              }
            })
          },
          check: function () {
            var date = findNamed(view, "dateLabel"), media = findNamed(view, "mediaRow")
            if (!view.compactLayout || !(media.width > date.width + 20))
              fail("the case needs a narrow view and a media wider than the date: " + [view.compactLayout, media.width, date.width])
            // Without align each element is centred on its own, as before.
            if (!near(date.x, Math.round((view.width - date.width) / 2)))
              fail("the date not centred " + date.x)
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                date: {
                  zone: "bottom-start",
                  style: "caps",
                  order: -1,
                  align: "start"
                }
              }
            })
          },
          check: function () {
            var date = findNamed(view, "dateLabel"), media = findNamed(view, "mediaRow")
            // The stack is centred and the date starts where the media does.
            if (!near(date.x, media.x) || !near(media.x, Math.round((view.width - media.width) / 2)))
              fail("not at the centred stack's start: " + [date.x, media.x, media.width])
            view.width = 1920
            view.height = 1080
          }
        }
      ]
    },
    {
      name: "a centred scaled element stays on the screen",
      phases: [
        {
          apply: function () {
            view.width = 1080
            view.height = 1920
            view.look = look({
              layout: {
                date: {
                  scale: 2
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            // Twice its width would be wider than the screen: it stops inside.
            var date = findNamed(view, "dateLabel"), r = view.drawnRect("date")
            if (!(date.width < view.width) || r.x < 0 || r.x + r.width > view.width)
              fail("the date leaves the screen: " + date.width + " wide, drawn at " + JSON.stringify(r) + ", screen " + view.width)
          }
        }
      ]
    },
    {
      name: "a check right after a change measures the laid-out view",
      phases: [
        {
          apply: function () {
            view.width = 1920
            view.height = 1080
            view.look = Layout.defaults()
          },
          check: function () {
            expectProblem("")
          }
        },
        // In the same turn as the resize, before any frame: the status line's
        // Flow still has the old scale's layout until checkGeometry lays it out.
        {
          apply: function () {
            view.width = 800
            view.height = 1000
            view.checkGeometry()
            shellRoot.saved = JSON.stringify(view.elementRects)
          },
          check: function () {
            if (JSON.stringify(view.elementRects) !== shellRoot.saved)
              fail("the check measured a half-laid-out view: " + shellRoot.saved + " then " + JSON.stringify(view.elementRects))
            view.width = 1920
            view.height = 1080
          }
        }
      ]
    },
    {
      name: "an offset off-screen",
      phases: [
        {
          apply: function () {
            view.width = 1920
            view.height = 1080
            view.look = look({
              layout: {
                status: {
                  offset: {
                    x: 0.3,
                    y: 0
                  }
                }
              }
            })
          },
          check: function () {
            expectProblem("element-offscreen")
          }
        }
      ]
    },
    {
      name: "an offset onto another zone's element",
      phases: [
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  offset: {
                    x: -0.4,
                    y: 0.07
                  }
                }
              }
            })
          },
          check: function () {
            expectProblem("element-overlap")
          }
        }
      ]
    },
    {
      name: "an offset element against its own stack",
      phases: [
        // The clock pulls up into the date by design; moved, that is an overlap.
        {
          apply: function () {
            view.look = look({
              layout: {
                clock: {
                  offset: {
                    x: 0,
                    y: 0.01
                  }
                }
              }
            })
          },
          check: function () {
            expectProblem("element-overlap")
          }
        }
      ]
    },
    {
      name: "an offset onto the field",
      phases: [
        {
          apply: function () {
            view.look = look({
              layout: {
                media: {
                  offset: {
                    x: 0.3,
                    y: -0.1
                  }
                }
              }
            })
          },
          check: function () {
            expectProblem("password-overlap")
          }
        }
      ]
    },
    {
      name: "the field moved up stays below the top third",
      phases: [
        {
          apply: function () {
            view.look = look({
              layout: {
                password: {
                  offset: {
                    x: 0,
                    y: -0.2
                  }
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            if (!(findNamed(view, "inputField").y >= view.height / 3))
              fail("field at " + findNamed(view, "inputField").y)
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                password: {
                  offset: {
                    x: 0,
                    y: -0.5
                  }
                }
              }
            })
          },
          check: function () {
            expectProblem("password-high")
          }
        }
      ]
    },
    {
      name: "a scale that overflows",
      phases: [
        {
          apply: function () {
            view.width = 1280
            view.height = 720
            view.look = look({
              layout: {
                clock: {
                  style: "poster",
                  scale: 2
                }
              }
            })
          },
          check: function () {
            expectProblem("password-overlap")
          }
        },
        {
          apply: function () {
            view.width = 1920
            view.height = 600
            view.look = look({
              preset: "zen",
              layout: {
                clock: {
                  hidden: false,
                  zone: "middle-start",
                  style: "poster",
                  scale: 2
                }
              }
            })
          },
          check: function () {
            expectProblem("element-offscreen")
          }
        }
      ]
    },
    {
      name: "an offset mirrors in right-to-left",
      phases: [
        // Where media sits without the offset.
        {
          apply: function () {
            view.width = 1920
            view.height = 1080
            view.look = Layout.defaults()
          },
          check: function () {
            expectProblem("")
            shellRoot.saved = view.drawnRect("media")
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                media: {
                  offset: {
                    x: 0.1,
                    y: -0.05
                  }
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            // Offsets are fractions of the screen: 10% right, 5% up.
            var media = findNamed(view, "mediaRow"), plain = shellRoot.saved, r = view.drawnRect("media")
            if (!near(r.x, plain.x + Math.round(0.1 * view.width)) || !near(r.y, plain.y + Math.round(-0.05 * view.height)))
              fail("offset " + [r.x, r.y] + " from " + [plain.x, plain.y])
            shellRoot.saved = {
              x: media.x,
              y: media.y,
              width: media.width
            }
          }
        },
        {
          apply: function () {
            view.rightToLeft = true
          },
          check: function () {
            expectProblem("")
            var media = findNamed(view, "mediaRow"), ltr = shellRoot.saved
            if (!near(media.x, view.width - ltr.x - ltr.width) || !near(media.y, ltr.y))
              fail("not mirrored: " + [media.x, media.y] + " for " + [ltr.x, ltr.y])
          }
        },
        {
          apply: function () {
            view.rightToLeft = false
          },
          check: function () {}
        }
      ]
    },
    {
      name: "a primary-only element on a secondary view",
      phases: [
        {
          apply: function () {
            view.look = look({
              layout: {
                clock: {
                  screens: "primary"
                }
              }
            })
          },
          check: function () {
            if (!findNamed(view, "clockLabel").visible || !findNamed(view, "dateLabel").visible)
              fail("primary view lost the clock or date")
          }
        },
        {
          apply: function () {
            view.primary = false
          },
          check: function () {
            expectProblem("")
            if (findNamed(view, "clockLabel").visible)
              fail("the clock shows on a secondary view")
            if (!findNamed(view, "dateLabel").visible)
              fail("the date vanished on a secondary view")
            if (view.elementRects.clock !== undefined)
              fail("a hidden clock has a rectangle")
            var input = findNamed(view, "passwordInput")
            if (!input.enabled || !input.activeFocus)
              fail("the secondary view's input isn't live")
          }
        },
        {
          apply: function () {
            view.primary = true
          },
          check: function () {}
        }
      ]
    },
    {
      name: "decorations ignore offsets",
      phases: [
        {
          apply: function () {
            view.look = look({
              preset: "sheet"
            })
          },
          check: function () {
            expectProblem("")
            shellRoot.saved = {
              surfaces: JSON.stringify(findNamed(view, "decoration").surfaces),
              clock: view.drawnRect("clock")
            }
          }
        },
        {
          apply: function () {
            view.look = look({
              preset: "sheet",
              layout: {
                clock: {
                  offset: {
                    x: -0.1,
                    y: 0.02
                  }
                }
              }
            })
          },
          check: function () {
            var surfaces = JSON.stringify(findNamed(view, "decoration").surfaces)
            if (surfaces !== shellRoot.saved.surfaces)
              fail("the sheet followed the offset: " + surfaces + ", was " + shellRoot.saved.surfaces)
            // The clock itself moved: 10% left, 2% down.
            var was = shellRoot.saved.clock, now = view.drawnRect("clock")
            if (!near(now.x, was.x - Math.round(0.1 * view.width)) || !near(now.y, was.y + Math.round(0.02 * view.height)))
              fail("clock not offset: " + [now.x, now.y] + " from " + [was.x, was.y])
          }
        }
      ]
    },
    {
      name: "shapes: a zone island keeps its place, a module island follows",
      phases: [
        {
          apply: function () {
            view.look = look({
              preset: "island"
            })
          },
          check: function () {
            expectProblem("")
            shellRoot.saved = JSON.stringify(surfaces())
          }
        },
        {
          apply: function () {
            view.look = look({
              preset: "island",
              layout: {
                clock: {
                  offset: {
                    x: 0.03,
                    y: 0.02
                  }
                }
              }
            })
          },
          check: function () {
            if (JSON.stringify(surfaces()) !== shellRoot.saved)
              fail("the zone island followed an offset: " + JSON.stringify(surfaces()))
          }
        },
        // The island as the media player's background: offset, scale and
        // the pill's own corners, wherever it goes.
        {
          apply: function () {
            view.look = look({
              layout: {
                media: {
                  zone: "top-center",
                  style: "pill",
                  offset: {
                    x: 0.03,
                    y: 0.02
                  },
                  scale: 1.5
                },
                date: {
                  hidden: true
                },
                clock: {
                  hidden: true
                }
              },
              background: {
                shapes: [around("media", 10, "black")]
              }
            })
          },
          check: function () {
            expectProblem("")
            var media = findNamed(view, "mediaRow")
            expectAround(view.drawnRect("media"), 10, "offset and scaled")
            if (!exact(view.shapeGeometry[0].radius, media.radius + 10))
              fail("not concentric: " + view.shapeGeometry[0].radius + " for " + media.radius)
            if (media.color.a !== 0 || media.border.width !== 0)
              fail("the absorbed pill still draws its surface")
            shellRoot.saved = view.drawnRect("media")
          }
        },
        // Late media: no player, no shape; it comes back around it.
        {
          apply: function () {
            view.activePlayer = null
          },
          check: function () {
            if (surfaces().length !== 0)
              fail("a shape around nothing playing: " + JSON.stringify(surfaces()))
            expectProblem("")
          }
        },
        {
          apply: function () {
            view.activePlayer = player
            player.trackTitle = "A much longer title that widens the pill"
          },
          check: function () {
            var now = view.drawnRect("media")
            if (!(now.width > shellRoot.saved.width))
              fail("the pill didn't widen: " + now.width)
            expectAround(now, 10, "a wider title")
          }
        },
        {
          apply: function () {
            player.trackTitle = "Evening Light"
          },
          check: function () {
            expectAround(view.drawnRect("media"), 10, "the title back")
          }
        },
        // Primary only: not on a secondary view, and no empty pill there.
        {
          apply: function () {
            view.look = look({
              layout: {
                media: {
                  screens: "primary"
                }
              },
              background: {
                shapes: [around("media", 4)]
              }
            })
          },
          check: function () {
            expectAround(view.drawnRect("media"), 4, "primary")
          }
        },
        {
          apply: function () {
            view.primary = false
          },
          check: function () {
            if (surfaces().length !== 0)
              fail("a shape around a primary-only module on a secondary view")
          }
        },
        {
          apply: function () {
            view.primary = true
            view.look = Layout.defaults()
          },
          check: function () {}
        }
      ]
    },
    {
      name: "shapes: a module panel mirrors right to left",
      phases: [
        {
          apply: function () {
            view.look = look({
              layout: {
                media: {
                  offset: {
                    x: 0.05,
                    y: -0.03
                  }
                }
              },
              background: {
                shapes: [
                  {
                    kind: "panel",
                    edge: "start",
                    wrap: {
                      modules: ["media"]
                    },
                    pad: 20,
                    border: {
                      color: "accent",
                      width: 2,
                      sides: "inner"
                    }
                  }
                ]
              }
            })
          },
          check: function () {
            expectProblem("")
            var r = view.drawnRect("media")
            var s = surfaces()[0]
            if (s.x !== 0 || s.width !== Math.ceil(r.x + r.width + 20))
              fail("the start panel: " + JSON.stringify(s) + " for " + JSON.stringify(r))
            shellRoot.saved = s
          }
        },
        {
          apply: function () {
            view.rightToLeft = true
          },
          check: function () {
            var s = surfaces()[0], ltr = shellRoot.saved
            if (!near(s.x, view.width - ltr.x - ltr.width) || s.width !== ltr.width || s.y !== ltr.y)
              fail("not mirrored: " + JSON.stringify(s))
            var line = view.shapeGeometry[0].line
            if (!line || line.x !== s.x)
              fail("the inner edge isn't on the inside: " + JSON.stringify(line))
          }
        },
        {
          apply: function () {
            view.rightToLeft = false
            view.look = Layout.defaults()
          },
          check: function () {}
        }
      ]
    },
    {
      name: "shapes: never part of the geometry check, never a fallback",
      phases: [
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  offset: {
                    x: 0.3,
                    y: 0
                  }
                }
              }
            })
          },
          check: function () {
            expectProblem("element-offscreen")
            shellRoot.saved = view.geometryKey
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  offset: {
                    x: 0.3,
                    y: 0
                  }
                }
              },
              background: {
                shapes: [
                  {
                    kind: "panel",
                    edge: "bottom",
                    wrap: {
                      modules: ["password", "account"]
                    },
                    pad: 200,
                    fill: {
                      color: "black",
                      opacity: 1
                    }
                  },
                  {
                    kind: "box",
                    wrap: {
                      modules: ["status"]
                    },
                    pad: {
                      x: 120,
                      y: 120
                    },
                    stretch: "across",
                    inset: 0
                  },
                  {
                    kind: "frame",
                    inset: 24,
                    style: "glow"
                  },
                  around("media", 0)]
              }
            })
          },
          check: function () {
            expectProblem("element-offscreen")
            if (view.geometryKey !== shellRoot.saved)
              fail("shapes changed the geometry key")
          }
        },
        {
          apply: function () {
            view.look = look({
              background: {
                shapes: [
                  {
                    kind: "panel",
                    edge: "bottom",
                    wrap: {
                      zones: ["bottom-center"]
                    },
                    pad: 200
                  },
                  {
                    kind: "box",
                    wrap: {
                      zones: ["middle-center", "top-center"]
                    },
                    stretch: "across",
                    pad: {
                      x: 0,
                      y: 120
                    },
                    fill: {
                      frost: true
                    }
                  }
                ]
              }
            })
            view.latchFallback = true
          },
          check: function () {
            if (view.fallbackPreset !== "" || shellRoot.fellBack !== 0)
              fail("a shape caused a fallback: " + view.layoutError)
            // The band moves the bottom row; nothing else does.
            if (!view.bottomBand)
              fail("a bottom panel around the bottom-center zone is a band")
            view.latchFallback = false
            view.look = Layout.defaults()
          }
        }
      ]
    },
    // The island lines up exactly: a zero-padding "surface" box that absorbs
    // the pill draws the pill's own surface. Each pair of grabs (the pill
    // alone, then absorbed) must be the same picture; the harness compares.
    {
      name: "shapes: absorb draws the module's own surface",
      phases: (function () {
          var out = []
          var tints = ["none", "accent", "solid"]
          var glasses = [undefined, 0.3]
          for (var t = 0; t < tints.length; t++)
            for (var g = 0; g < glasses.length; g++)
              (function (tint, glass, at) {
                  var media = {
                    zone: "top-center",
                    style: "pill",
                    offset: {
                      x: 0.0131,
                      y: 0.0207
                    },
                    scale: 1.35
                  }
                  if (glass !== undefined)
                    media.glass = glass
                  var entry = {
                    layout: {
                      media: media,
                      date: {
                        hidden: true
                      },
                      clock: {
                        hidden: true
                      }
                    },
                    glass: {
                      tint: tint
                    }
                  }
                  out.push({
                    apply: function () {
                      view.look = look(entry)
                    },
                    check: function () {
                      expectProblem("")
                      grab("absorb-" + at + "-alone")
                    }
                  })
                  out.push({
                    apply: function () {
                      var absorbed = JSON.parse(JSON.stringify(entry))
                      absorbed.background = {
                        shapes: [around("media", 0)]
                      }
                      view.look = look(absorbed)
                    },
                    check: function () {
                      expectAround(view.drawnRect("media"), 0, "zero padding")
                      grab("absorb-" + at + "-shape")
                      console.log("PLACEMENT_PIXELS absorb-" + at + "-alone.ppm absorb-" + at + "-shape.ppm " + tint + " " + glass)
                    }
                  })
                })(tints[t], glasses[g], t * glasses.length + g)
          out.push({
            apply: function () {
              view.look = Layout.defaults()
            },
            check: function () {}
          })
          return out
        })()
    },
    {
      name: "weather arriving late re-runs the check",
      phases: [
        {
          apply: function () {
            view.weather = null
            view.look = look({
              layout: {
                weather: {
                  hidden: false,
                  zone: "middle-center",
                  offset: {
                    x: 0,
                    y: 0.2
                  }
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            if (findNamed(view, "weatherBlock").visible || view.elementRects.weather !== undefined)
              fail("weather shows without data")
          }
        },
        {
          apply: function () {
            view.weather = shellRoot.sampleWeather
          },
          check: function () {
            expectProblem("element-overlap")
            if (!findNamed(view, "weatherBlock").visible)
              fail("the weather didn't show")
          }
        },
        {
          apply: function () {
            view.weather = null
          },
          check: function () {
            expectProblem("")
          }
        }
      ]
    },
    {
      name: "weather glass, details and place",
      phases: [
        {
          apply: function () {
            view.weather = shellRoot.sampleWeather
            view.look = look({
              layout: {
                weather: {
                  hidden: false,
                  style: "pill",
                  glass: 0.3,
                  screens: "primary"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var surface = findNamed(view, "weatherSurface")
            if (!surface.visible || !near(surface.color.a * 1000, view.glassAt(0.3).a * 1000))
              fail("weather glass " + surface.color.a)
            if (findNamed(view, "weatherBlock").width >= 200)
              fail("the temperature alone is wide: " + findNamed(view, "weatherBlock").width)
            shellRoot.saved = findNamed(view, "weatherBlock").width
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                weather: {
                  hidden: false,
                  style: "pill",
                  details: "full",
                  location: true
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            if (!(findNamed(view, "weatherBlock").width > shellRoot.saved))
              fail("the details didn't widen the pill")
          }
        },
        {
          apply: function () {
            view.primary = false
          },
          check: function () {
            if (!findNamed(view, "weatherBlock").visible)
              fail("weather left a secondary view")
          }
        },
        {
          apply: function () {
            view.primary = true
            view.look = look({
              layout: {
                weather: {
                  hidden: false,
                  screens: "primary"
                }
              }
            })
          },
          check: function () {}
        },
        {
          apply: function () {
            view.primary = false
          },
          check: function () {
            if (findNamed(view, "weatherBlock").visible)
              fail("a primary-only weather on a secondary view")
          }
        },
        {
          apply: function () {
            view.primary = true
            view.weather = null
            view.look = Layout.defaults()
          },
          check: function () {}
        }
      ]
    },
    {
      name: "status sources only while an item needs them",
      phases: [
        {
          apply: function () {
            view.look = Layout.defaults()
          },
          check: function () {
            if (sources() !== "0,0,0" || view.systemShown)
              fail("sources without items: " + sources() + " " + view.systemShown)
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  items: ["volume", "bluetooth", "keyboard", "network"]
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            if (sources() !== "1,1,1" || view.systemShown)
              fail("sources for three items: " + sources() + " " + view.systemShown)
            for (var name of ["volume", "bluetooth", "keyboard", "network"])
              if (!findNamed(view, name + "Status").visible)
                fail(name + " doesn't show")
            if (findNamed(view, "batteryStatus"))
              fail("an item not named is made")
            if (view.volumePercent !== 64 || view.keyboardLayout === "")
              fail("readings " + [view.volumePercent, view.keyboardLayout])
          }
        },
        // The pill shows a layout short: "English (US, intl., with dead
        // keys)" reads ENG.
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  items: ["keyboard"],
                  style: "pill"
                }
              }
            })
          },
          check: function () {
            if (!visibleText(findNamed(view, "keyboardStatus"), "ENG"))
              fail("the keyboard item doesn't read ENG for " + view.keyboardLayout)
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  items: ["uptime"],
                  style: "system"
                }
              }
            })
          },
          check: function () {
            if (sources() !== "0,0,0")
              fail("sources after the items went: " + sources())
            if (!view.uptimeWanted || view.loadWanted || view.memoryWanted)
              fail("/proc reads " + [view.uptimeWanted, view.loadWanted, view.memoryWanted])
          }
        },
        // A reading survives the display sleeping (nothing is read then),
        // and goes once the status stops listing it. The fixture's
        // /proc/uptime holds 273947.62.
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  items: ["uptime"]
                }
              }
            })
          },
          ready: function () {
            return view.systemUptime > 0
          },
          check: function () {
            if (!near(view.systemUptime, 273947.62) || !view.uptimeWanted || !findNamed(view, "uptimeStatus").visible)
              fail("the uptime reading " + [view.systemUptime, view.uptimeWanted])
          }
        },
        {
          apply: function () {
            view.displayAwake = false
          },
          check: function () {
            if (view.uptimeWanted || view.systemShown)
              fail("/proc is read while the display sleeps")
            if (!near(view.systemUptime, 273947.62) || !findNamed(view, "uptimeStatus").visible)
              fail("the display sleeping dropped the reading: " + view.systemUptime)
          }
        },
        {
          apply: function () {
            // The look first: waking with uptime still listed would start a read.
            view.look = look({
              layout: {
                status: {
                  items: ["volume"]
                }
              }
            })
            view.displayAwake = true
          },
          check: function () {
            if (view.systemUptime !== -1)
              fail("a reading no longer listed is kept: " + view.systemUptime)
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  items: ["volume"],
                  hidden: true
                }
              }
            })
          },
          check: function () {
            if (sources() !== "0,0,0")
              fail("sources for a hidden status: " + sources())
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  items: ["volume"]
                }
              }
            })
            Fixture.Sources.volumeAvailable = false
          },
          check: function () {
            expectProblem("")
            if (findNamed(view, "statusFooter").visible || view.elementRects.status !== undefined)
              fail("an empty status shows")
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  items: ["volume", "network"]
                }
              }
            })
          },
          check: function () {
            if (findNamed(view, "volumeStatus").visible || !findNamed(view, "networkStatus").visible)
              fail("an unavailable item shows")
            Fixture.Sources.volumeAvailable = true
          }
        },
        // A host's samples (Lock Studio): no source of the view's own.
        {
          apply: function () {
            view.liveSources = false
            view.hasVolume = true
            view.volumePercent = 30
            view.volumeMuted = true
          },
          check: function () {
            if (sources() !== "0,0,0")
              fail("sources with liveSources false: " + sources())
            if (!findNamed(view, "volumeStatus").visible)
              fail("the sample volume doesn't show")
          }
        },
        {
          apply: function () {
            view.liveSources = true
            view.look = Layout.defaults()
          },
          check: function () {}
        }
      ]
    },
    // The disc turns only while the player plays, with GPU rendering (the
    // offscreen renderer is software: gpuRendering is set by hand, as the
    // video suite does), motion not reduced, the display awake and the
    // element shown; stopped, it goes back upright. The other new styles
    // draw inside the screen and never turn.
    {
      name: "the media disc turns only while it may",
      phases: [
        {
          apply: function () {
            view.gpuRendering = false
            view.look = look({
              layout: {
                media: {
                  style: "disc"
                }
              }
            })
          },
          check: function () {
            expectProblem("")
            var media = findNamed(view, "mediaRow"), turn = discAnimator(media)
            if (turn.running)
              fail("the disc turns under the software renderer")
            if (findNamed(media, "albumArt").rotation !== 0)
              fail("the disc isn't upright")
            if (!findNamed(media, "discHole").visible)
              fail("the disc has no centre hole")
            if (view.reduceMotion)
              fail("the stand-in Commons reduces motion")
          }
        },
        {
          apply: function () {
            view.gpuRendering = true
          },
          check: function () {
            var turn = discAnimator(findNamed(view, "mediaRow"))
            if (!turn.running || turn.paused)
              fail("the disc doesn't turn while playing: " + [turn.running, turn.paused])
          }
        },
        {
          apply: function () {
            view.reduceMotion = true
          },
          check: function () {
            var media = findNamed(view, "mediaRow")
            if (discAnimator(media).running || findNamed(media, "albumArt").rotation !== 0)
              fail("the disc turns with reduced motion: " + findNamed(media, "albumArt").rotation)
          }
        },
        {
          apply: function () {
            view.reduceMotion = false
            player.isPlaying = false
          },
          check: function () {
            var turn = discAnimator(findNamed(view, "mediaRow"))
            if (!turn.running || !turn.paused)
              fail("the disc turns while paused: " + [turn.running, turn.paused])
          }
        },
        {
          apply: function () {
            player.isPlaying = true
            view.displayAwake = false
          },
          check: function () {
            var media = findNamed(view, "mediaRow")
            if (discAnimator(media).running || findNamed(media, "albumArt").rotation !== 0)
              fail("the disc turns while blanked: " + findNamed(media, "albumArt").rotation)
          }
        },
        {
          apply: function () {
            view.displayAwake = true
            view.look = look({
              layout: {
                media: {
                  style: "disc",
                  hidden: true
                }
              }
            })
          },
          check: function () {
            if (discAnimator(findNamed(view, "mediaRow")).running)
              fail("a hidden disc turns")
          }
        },
        {
          apply: function () {
            view.look = look({
              layout: {
                media: {
                  style: "card"
                }
              }
            })
          },
          check: function () {
            var media = findNamed(view, "mediaRow")
            if (discAnimator(media).running || findNamed(media, "albumArt").rotation !== 0)
              fail("the card's thumbnail is turned: " + findNamed(media, "albumArt").rotation)
            view.look = look({
              layout: {
                media: {
                  style: "minimal"
                }
              }
            })
          }
        },
        {
          apply: function () {},
          check: function () {
            expectProblem("")
            var media = findNamed(view, "mediaRow"), line = findNamed(media, "mediaMinimal")
            if (line.text !== "\u266a Evening Light \u2014 Sample Artist")
              fail("the minimal line: " + line.text)
            if (findNamed(media, "albumArt").visible || findNamed(media, "mediaControls").visible)
              fail("the minimal style shows a cover or controls")
            if (media.color.a !== 0)
              fail("the minimal style has a surface")
            view.look = look({
              layout: {
                media: {
                  style: "hero"
                }
              }
            })
          }
        },
        {
          apply: function () {},
          check: function () {
            expectProblem("")
            var media = findNamed(view, "mediaRow"), art = findNamed(media, "albumArt")
            if (!art.visible || art.width !== media.width || art.width < 240)
              fail("the hero's cover: " + art.width + " in " + media.width)
            if (findNamed(media, "mediaTitle").y < art.height || findNamed(media, "mediaArtist").y < findNamed(media, "mediaTitle").y)
              fail("the title and artist belong under the cover")
            if (findNamed(media, "mediaControls").visible)
              fail("the hero has no controls")
            view.gpuRendering = false
            view.look = Layout.defaults()
          }
        }
      ]
    },
    {
      name: "latchFallback false reports, true falls back",
      phases: [
        {
          apply: function () {
            view.look = look({
              layout: {
                status: {
                  offset: {
                    x: 0.3,
                    y: 0
                  }
                }
              }
            })
          },
          check: function () {
            expectProblem("element-offscreen")
            if (view.layoutError !== "")
              fail("layoutError set while only reporting: " + view.layoutError)
          }
        },
        {
          apply: function () {
            view.latchFallback = true
            view.checkGeometry()
          },
          check: function () {
            if (view.fallbackPreset !== "foamy" || view.layoutError !== "element-offscreen" || shellRoot.fellBack !== 1)
              fail("expected the foamy fallback: " + [view.fallbackPreset, view.layoutError, shellRoot.fellBack])
            if (view.geometryProblem() !== "")
              fail("foamy has a problem: " + view.geometryProblem())
            shellRoot.fellBack = 0
            view.latchFallback = false
            view.look = Layout.defaults()
          }
        }
      ]
    }
  ]

  Timer {
    id: step
    // Above the view's 300 ms geometry debounce. Its timer restarts on each
    // geometry change and fires late on a loaded machine, so a check also
    // waits while view.geometryPending (polled every 50 ms, for at most
    // 10 s): until then geometryProblemCode is the previous phase's.
    interval: 450
    repeat: true
    running: true
    property bool applied: false
    property double waitingSince: 0
    onTriggered: {
      shellRoot.polishAll(view)
      // A phase with `ready` also waits until that holds (a reading that
      // loads on its own), with the same polling and limit.
      var current = applied ? shellRoot.cases[shellRoot.caseAt].phases[shellRoot.phase] : null
      if (applied && (view.geometryPending || (current.ready && !current.ready()))) {
        if (!waitingSince)
          waitingSince = Date.now()
        else if (Date.now() - waitingSince > 10000)
          return shellRoot.fail(view.geometryPending ? "the geometry never settled" : "never became ready")
        interval = 50
        return
      }
      waitingSince = 0
      interval = 450
      if (shellRoot.caseAt >= shellRoot.cases.length) {
        console.log("PLACEMENT_PASS: " + shellRoot.cases.length + " cases")
        running = false
        Qt.quit()
        return
      }
      var item = shellRoot.cases[shellRoot.caseAt]
      var phase = item.phases[shellRoot.phase]
      shellRoot.label = item.name + " #" + shellRoot.phase
      if (!applied) {
        phase.apply()
        applied = true
        return
      }
      phase.check()
      applied = false
      if (!running)
        return
      if (++shellRoot.phase === item.phases.length) {
        console.log("placement ok: " + item.name)
        shellRoot.phase = 0
        shellRoot.caseAt++
      }
    }
  }
}
