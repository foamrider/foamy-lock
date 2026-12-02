pragma ComponentBehavior: Bound
import QtQuick
import "kit"

// A number in grid steps with − and + on either side, and its pixels after
// it: an offset's X or Y in the inspector. `value` is the caller's (steps,
// one decimal); committed(steps) asks for a change. Typing a number and
// Enter (or leaving the field) commits it; Esc puts the value back.
// Up/Down step by one, Page Up/Down by five, on the field and on the
// buttons alike. Never takes the keyboard by itself. A refused paste says
// why under the row until the next edit.
FocusScope {
  id: field

  property string label: ""
  // The accessible name (e.g. "Offset X").
  property string name: label
  property real value: 0
  // The value in pixels, in words ("45 px").
  property string detail: ""

  signal committed(real value)

  implicitHeight: row.height + (pasteError.visible ? pasteError.anchors.topMargin + pasteError.implicitHeight : 0)
  implicitWidth: row.implicitWidth

  Accessible.role: Accessible.SpinBox
  Accessible.name: name
  Accessible.description: detail
  Accessible.onIncreaseAction: field.stepBy(1)
  Accessible.onDecreaseAction: field.stepBy(-1)

  function format(v) {
    return FoamyI18n.number(v, Math.round(v) === v ? 0 : 1)
  }

  // The typed text as steps (one decimal), or NaN.
  function parse(text) {
    var cleaned = String(text).trim().replace(/\u2212/g, "-").replace(",", ".")
    if (!/^[-+]?\d{1,3}(\.\d*)?$/.test(cleaned))
      return NaN
    return Math.round(Number(cleaned) * 10) / 10
  }

  function stepBy(steps) {
    committed(Math.round((value + steps) * 10) / 10)
  }

  function keyStep(event) {
    var steps = {}
    steps[Qt.Key_Up] = 1
    steps[Qt.Key_Down] = -1
    steps[Qt.Key_PageUp] = 5
    steps[Qt.Key_PageDown] = -5
    if (steps[event.key] === undefined)
      return false
    stepBy(steps[event.key])
    return true
  }

  Row {
    id: row
    height: FoamyStyle.controlHeight - 6
    spacing: FoamyStyle.gapTiny

    Text {
      textFormat: Text.PlainText
      width: FoamyStyle.unitWidthCompact
      height: parent.height
      verticalAlignment: Text.AlignVCenter
      horizontalAlignment: Text.AlignLeft
      text: field.label
      color: FoamyPalette.secondaryText
      font.family: FoamyStyle.fontFamily
      font.pixelSize: FoamyStyle.font.body
    }

    StepButton {
      text: "\u2212"
      steps: -1
      name: FoamyI18n.t("studio.less", field.name)
    }

    // A SafeTextField, never a TextInput: an editable TextInput reads the
    // whole clipboard on the UI thread on every clipboard change and on
    // paste, with no byte cap or deadline.
    SafeTextField {
      id: input
      width: 44
      height: parent.height
      cornerRadius: FoamyStyle.radiusSmall
      leftPadding: FoamyStyle.gapSmall
      rightPadding: FoamyStyle.gapSmall
      horizontalAlignment: Text.AlignHCenter
      maximumLength: 7
      translate: FoamyI18n.t
      foreground: FoamyPalette.text
      accent: FoamyPalette.accent
      Accessible.name: field.name

      // A number typed since the field last showed its value.
      property bool dirty: false

      // Shows the value until a number is typed, also while the field has
      // the keys: a value that changes meanwhile (an Undo after Enter) shows,
      // so leaving the field never sends an older one back. Qt's default
      // restore mode would put back an older text when typing starts.
      Binding on text {
        value: field.format(field.value)
        when: !input.dirty
        restoreMode: Binding.RestoreNone
      }
      onTextEdited: dirty = true
      onInputActiveFocusChanged: if (inputActiveFocus)
        selectAll()
      onEditingFinished: {
        var steps = field.parse(text)
        if (!isNaN(steps) && steps !== field.value)
          field.committed(steps)
        // The value shows again: a refused or unchanged number goes.
        dirty = false
      }
      onKeyPressed: function (event) {
        if (event.key === Qt.Key_Escape) {
          dirty = false
          selectAll()
          event.accepted = true
        } else if (field.keyStep(event)) {
          event.accepted = true
          // After the caller has taken the new value.
          Qt.callLater(function () {
            input.dirty = false
            input.text = field.format(field.value)
            input.selectAll()
          })
        }
      }
    }

    StepButton {
      text: "+"
      steps: 1
      name: FoamyI18n.t("studio.more", field.name)
    }

    Text {
      textFormat: Text.PlainText
      height: parent.height
      leftPadding: FoamyStyle.gapSmall
      verticalAlignment: Text.AlignVCenter
      text: field.detail
      color: FoamyPalette.mutedText
      font.family: FoamyStyle.fontFamily
      font.pixelSize: FoamyStyle.font.bodySmall
    }
  }

  // Too large, timed out or not plain text: the kit's field reports it and
  // leaves showing it to the caller. Its text changes clear it.
  Text {
    id: pasteError
    readonly property string message: input.pasteError !== "" ? FoamyI18n.t(input.pasteError) : ""
    visible: message !== ""
    anchors.top: row.bottom
    anchors.topMargin: FoamyStyle.gapTiny
    width: row.width
    text: message
    textFormat: Text.PlainText
    horizontalAlignment: Text.AlignLeft
    wrapMode: Text.WordWrap
    // On the inspector pane's menuFill.
    color: FoamyPalette.onSurface(FoamyPalette.error, FoamyPalette.menuFill)
    font.family: FoamyStyle.fontFamily
    font.pixelSize: FoamyStyle.font.caption
    Accessible.role: Accessible.AlertMessage
    Accessible.name: message
  }

  component StepButton: Rectangle {
    id: button
    property string text: ""
    property string name: ""
    property int steps: 1
    width: height
    height: row.height
    radius: FoamyStyle.radiusSmall
    color: buttonMouse.containsMouse ? FoamyPalette.hoverFill : "transparent"
    border.width: activeFocus ? 2 : 0
    border.color: FoamyPalette.accent
    activeFocusOnTab: false
    Accessible.role: Accessible.Button
    Accessible.name: name
    Accessible.onPressAction: field.stepBy(steps)

    Text {
      textFormat: Text.PlainText
      anchors.centerIn: parent
      text: button.text
      color: FoamyPalette.text
      font.family: FoamyStyle.fontFamily
      font.pixelSize: FoamyStyle.font.subtitle
    }
    MouseArea {
      id: buttonMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: field.stepBy(button.steps)
    }
  }
}
