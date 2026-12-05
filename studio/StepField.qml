pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons as Commons
import "kit"

// Offsets use tenths of a grid step. Shape dimensions use pixels or percent.
// Enter or focus loss commits the inline draft. Escape restores the value.
// Arrows step by one, Page Up/Down by five, and Shift+Up/Down by stepSize.
FocusScope {
  id: field

  property string label: ""
  // The accessible name (e.g. "Offset X").
  property string name: label
  property real value: 0
  // The selected module or shape. A new target can have the same value.
  property var editOwner: null
  onEditOwnerChanged: resetDraft()
  required property real from
  required property real to
  property real stepSize: 1
  // The value in pixels, in words ("45 px").
  property string detail: ""

  signal committed(real value)

  implicitHeight: row.height + (pasteError.visible ? pasteError.anchors.topMargin + pasteError.implicitHeight : 0)
  implicitWidth: row.implicitWidth

  function format(v) {
    return FoamyI18n.number(v, Math.round(v) === v ? 0 : 1)
  }

  // A model or target change also cancels a pending paste and its undo history.
  readonly property string formattedValue: format(value)
  property bool dirty: false
  property bool invalid: false
  onValueChanged: resetDraft()
  onFormattedValueChanged: if (!dirty)
    resetDraft()
  onVisibleChanged: if (!visible)
    resetDraft()

  function resetDraft() {
    dirty = false
    invalid = false
    input.resetEdit(format(value))
    if (input.activeFocus)
      input.selectAll()
  }

  // The inspector normally reveals just the focused input. Include the
  // feedback below it once the layout has grown, also on the shapes page.
  onImplicitHeightChanged: if (activeFocus && pasteError.visible)
    Qt.callLater(revealFeedback)
  onActiveFocusChanged: if (activeFocus && pasteError.visible)
    Qt.callLater(revealFeedback)

  function revealFeedback() {
    if (!activeFocus || !visible || !pasteError.visible)
      return
    for (let view = parent; view; view = view.parent) {
      if (view instanceof Flickable) {
        const top = mapToItem(view.contentItem, 0, 0).y
        const bottom = top + implicitHeight + FoamyStyle.gap
        if (bottom > view.contentY + view.height)
          view.contentY = Math.max(0, Math.min(top, view.contentHeight - view.height, bottom - view.height))
        return
      }
    }
  }

  function parse(source) {
    const zero = Commons.I18n.zeroDigit.charCodeAt(0)
    const number = source.trim().replace(/[^0-9]/g, ch => {
      const digit = ch.charCodeAt(0) - zero
      if (digit >= 0 && digit <= 9)
        return String(digit)
      if (ch === Commons.I18n.decimal || ch === ",")
        return "."
      return ch === "\u2212" ? "-" : ch
    })
    return /^[-+]?(?:\d+(?:\.\d*)?|\.\d+)$/.test(number) ? Number(number) : NaN
  }

  function accepts(number) {
    return Number.isInteger(stepSize === 1 ? number : number * 10) && number >= from && number <= to
  }

  function finish() {
    if (!dirty || !visible || !enabled)
      return
    const number = parse(input.text)
    if (!accepts(number)) {
      invalid = true
      return
    }
    submit(number)
    resetDraft()
  }

  function submit(number) {
    if (visible && enabled && accepts(number) && number !== value)
      committed(number)
  }

  function stepBy(steps) {
    submit(Math.max(from, Math.min(to, Math.round((value + steps) * 10) / 10)))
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

    FoamyNumberInput {
      id: input
      objectName: "studioStepInput"
      width: Math.max(44, Math.ceil(digitMetrics.advanceWidth("-000.0")) + 2 * FoamyStyle.controlPaddingX + 2 * FoamyStyle.borderWidth)
      height: parent.height
      maximumLength: 7
      horizontalAlignment: Text.AlignRight
      Accessible.name: field.name
      Accessible.description: pasteError.visible ? pasteError.message : field.detail
      currentValue: field.value
      from: field.from
      to: field.to
      stepSize: field.stepSize
      validatePaste: proposed => field.accepts(field.parse(proposed)) ? "" : "studio.number.range"
      Component.onCompleted: field.resetDraft()
      onSetNumber: number => field.submit(number)
      onStepNumber: direction => field.stepBy(direction * stepSize)
      onTextEdited: {
        field.dirty = true
        field.invalid = false
      }
      onAccepted: field.finish()
      onEditingFinished: field.finish()
      onInputActiveFocusChanged: if (inputActiveFocus)
        selectAll()
      onKeyPressed: function (event) {
        const key = event.key
        const fine = (event.modifiers & Qt.ShiftModifier) !== 0
        if (key === Qt.Key_Up || key === Qt.Key_Down)
          field.stepBy((key === Qt.Key_Up ? 1 : -1) * (fine ? stepSize : 1))
        else if (key === Qt.Key_PageUp || key === Qt.Key_PageDown)
          field.stepBy(key === Qt.Key_PageUp ? 5 : -5)
        else if (key !== Qt.Key_Escape)
          return
        field.resetDraft()
        event.accepted = true
      }

      FontMetrics {
        id: digitMetrics
        font: input.font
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

  // Keep the correction beside its draft, including after Tab leaves the field.
  Text {
    id: pasteError
    readonly property string reason: input.pasteError || (field.invalid ? "studio.number.range" : "")
    readonly property string message: reason ? FoamyI18n.t(reason, [field.format(field.from), field.format(field.to), field.format(field.stepSize)]) : ""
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
