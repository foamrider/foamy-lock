import QtQuick
import Quickshell
import Quickshell.Services.Greetd

ShellRoot {
  id: test
  readonly property string scenario: Quickshell.env("FOAMY_SCENARIO")
  property int step: 0
  property real shortSwitcherWidth: 0
  property rect restingField
  property bool movedLeft: false
  property bool movedRight: false

  Timer {
    id: feedbackSettled
    interval: 400
    onTriggered: {
      try {
        test.expect(first.keys.activeFocus && first.fieldGeometry === test.restingField, "feedback moved focus or failed to return to the layout")
        if (test.step === 10) {
          test.expect(!test.movedLeft && !test.movedRight, "a greeter service error shook the field")
          test.step++
          Greetd.authFailure("fixture rejection")
          restart()
        } else {
          test.expect(test.movedLeft === (test.scenario === "shake") && test.movedRight === (test.scenario === "shake"), "unexpected password rejection movement")
          test.finish()
        }
      } catch (error) {
        console.error(error)
        Qt.exit(1)
      }
    }
  }

  component GreeterWindow: Window {
    id: win
    width: 1280
    height: 900
    visible: true
    readonly property alias keys: keys
    property bool twoLayouts: false
    property alias layoutLabel: label.text
    readonly property real lockLeft: field.x + lock.x
    readonly property rect switcher: Qt.rect(layoutIndicator.x + hit.x, layoutIndicator.y + hit.y, hit.width, hit.height)
    readonly property rect fieldGeometry: Qt.rect(field.x, field.y, field.width, field.height)
    readonly property rect stockGeometry: Qt.rect((width - 286) / 2, (logo ? logo.y + logo.height : 0) + 40, 286, 48)
    readonly property var sceneLoader: contentItem.children.find(child => child instanceof Loader)
    readonly property int bands: logo ? logo.children.filter(child => child.modelData !== undefined && child.visible).length : 0

    // The wordmark and field share a parent and creation context in Splash.qml.
    property Item logo: null
    Component.onCompleted: {
      logo = Qt.createComponent("Logo.qml").createObject(contentItem, {
        color: "#7aa2f7",
        width: Qt.binding(() => Math.min(810, win.width - 80))
      })
      logo.anchors.centerIn = contentItem
      logo.height = Qt.binding(() => logo.width * 19 / 81)
    }

    Item {
      id: field
      width: 286
      height: 48
      x: (parent.width - width) / 2
      y: (win.logo ? win.logo.y + win.logo.height : 0) + 40

      Item {
        id: lock
        anchors.right: parent.left
        anchors.rightMargin: 15
        anchors.verticalCenter: parent.verticalCenter
        height: parent.height * 0.8
        width: height * 84 / 96
      }
    }

    // The switcher's label changes with the selected keyboard layout.
    Item {
      id: layoutIndicator
      width: toggle.width
      height: toggle.height
      visible: win.twoLayouts
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.margins: 32
      Row {
        id: toggle
        spacing: 10
        Text {
          id: label
          text: "US"
          font.pixelSize: 16
        }
        Item {
          width: 20
          height: 14
        }
      }
      MouseArea {
        id: hit
        anchors.fill: parent
        anchors.margins: -8
      }
    }

    TextInput {
      id: keys
      focus: true
      opacity: 0
      echoMode: TextInput.Password
    }
  }

  GreeterWindow {
    id: first
    onFieldGeometryChanged: {
      if (test.step >= 10) {
        test.movedLeft = test.movedLeft || fieldGeometry.x < test.restingField.x
        test.movedRight = test.movedRight || fieldGeometry.x > test.restingField.x
      }
    }
  }
  GreeterWindow {
    id: second
  }
  Text {
    id: defaultText
  }

  function expect(value, message) {
    if (!value)
      throw new Error(message)
  }

  function checkStock(win) {
    expect(win.bands === 5, "stock wordmark has " + win.bands + " visible bands")
    expect(win.fieldGeometry === win.stockGeometry, "stock field is " + win.fieldGeometry + ", expected " + win.stockGeometry)
  }

  function checkPublished(win, focused) {
    const loader = win.sceneLoader
    expect(loader.visible && loader.status === Loader.Ready, "published scene is unavailable")
    const view = loader.item.view
    expect(view.effectiveLook.preset === "fluent", "published preset was lost")
    const field = view.elementItem("password")
    const pill = field.children.find(child => child.objectName === "cardPill")
    const inner = pill.mapToItem(win.contentItem, 0, 0, pill.width, pill.height)
    expect(win.fieldGeometry === inner, "Fluent field is " + win.fieldGeometry + ", inner pill is " + inner)
    expect(!field.visible && !loader.enabled, "scene offers another input field")
    expect(win.bands === 0, "stock wordmark covers the layout")
    expect(view.elementItem("account").visible === focused, "account visibility does not follow keyboard focus (focused=" + focused + ")")
    expect(view.elementItem("clock").visible, "clock is missing")
  }

  function checkSwitcher() {
    const field = first.fieldGeometry
    const hit = first.switcher
    const view = first.sceneLoader.item.view
    const account = view.elementItem("account")
    const bounds = account.mapToItem(first.contentItem, 0, 0, account.width, account.height)
    expect(view.effectiveLook.preset === "flat" && account.visible, "bottom-end account is missing")
    expect(field.y + field.height <= bounds.y || bounds.y + bounds.height <= field.y || field.x + field.width <= bounds.x || bounds.x + bounds.width <= first.lockLeft, "stock field covers the account")
    expect(first.sceneLoader.visible && field.width >= 200 && first.lockLeft >= 0, "stock field is unusable beside keyboard switcher: " + field)
    expect(field.x + field.width <= hit.x || field.y + field.height <= hit.y, "stock field overlaps keyboard switcher: " + field + " vs " + hit)
  }

  function finish() {
    console.log("PASS greetd " + scenario)
    Qt.quit()
  }

  function advance() {
    if (step === 0) {
      first.requestActivate()
      step++
    } else if (step === 1 && first.keys.activeFocus) {
      if (first.sceneLoader?.item?.view.geometryPending || second.sceneLoader?.item?.view.geometryPending)
        return
      if (scenario === "invalid" || scenario === "missing") {
        expect(first.sceneLoader && (scenario === "missing" ? first.sceneLoader.status === Loader.Error : first.sceneLoader.status === Loader.Ready), "unexpected loader state for " + scenario)
        checkStock(first)
        finish()
        return
      }
      if (scenario === "shake" || scenario === "still") {
        expect(first.sceneLoader.visible, "the custom field must be active")
        restingField = first.fieldGeometry
        step = 10
        Greetd.error("fixture service error")
        feedbackSettled.start()
        return
      }
      if (scenario === "corner" || scenario === "poster") {
        expect(first.sceneLoader.visible && first.sceneLoader.item.view.effectiveLook.preset === scenario, "edge preset is unavailable")
        expect(first.lockLeft >= 0, "stock lock clips at x=" + first.lockLeft)
        finish()
        return
      }
      if (scenario === "switcher") {
        const view = first.sceneLoader.item.view
        const field = view.elementItem("password")
        const intended = field.mapToItem(first.contentItem, 0, 0, field.width, field.height)
        expect(first.fieldGeometry === intended, "safe placement moved with one keyboard layout")
        first.twoLayouts = true
        checkSwitcher()
        shortSwitcherWidth = first.switcher.width
        first.layoutLabel = "Norwegian (with dead keys)"
        step = 4
        return
      }
      checkPublished(first, true)
      checkPublished(second, false)
      const clock = first.sceneLoader.item.view.elementItem("clock")
      const label = clock.children.find(child => child instanceof Text && child.visible)
      expect(clock.styleName === "serif" && label && label.renderType === Text.CurveRendering, "Serif clock rendering")
      clock.styleName = "thin"
      expect(label.renderType === defaultText.renderType, "Thin clock retained Serif rendering")
      second.requestActivate()
      step++
    } else if (step === 4 && first.switcher.width > shortSwitcherWidth) {
      checkSwitcher()
      first.width = 360
      step++
    } else if (step === 5 && first.contentItem.width === 360 && !first.sceneLoader.item.view.geometryPending) {
      checkSwitcher()
      finish()
    } else if (step === 2 && second.keys.activeFocus) {
      checkPublished(first, false)
      checkPublished(second, true)
      // Unload a working scene, then resize: the stock bindings must be live again.
      second.sceneLoader.active = false
      checkStock(second)
      second.width = 700
      second.height = 1000
      step++
    } else if (step === 3 && second.contentItem.width === 700 && second.contentItem.height === 1000) {
      checkStock(second)
      expect(second.keys.activeFocus, "stock field lost keyboard focus on fallback")
      finish()
    }
  }

  Timer {
    interval: 16
    repeat: true
    running: true
    onTriggered: {
      try {
        test.advance()
      } catch (error) {
        console.error("FAIL greetd " + test.scenario + " step " + test.step + ": " + error)
        Qt.exit(1)
      }
    }
  }
}
