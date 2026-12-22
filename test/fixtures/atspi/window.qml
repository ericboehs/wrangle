// The AT-SPI acceptance fixture for Qt: `qml6 window.qml`.
import QtQuick
import QtQuick.Controls

ApplicationWindow {
    id: win
    visible: true
    width: 600
    height: 500
    title: "atspi-qt"
    property int count: 0
    property int tick: 0
    Timer { interval: 100; running: true; repeat: true; onTriggered: win.tick++ }
    Column {
        anchors.centerIn: parent
        spacing: 8
        Label { text: "count " + win.count }
        Label { text: "tick " + win.tick }
        Button { text: "Add one"; onClicked: win.count++ }
        Button { text: "Do nothing" }
        Button { id: remove; text: "Remove me"; onClicked: remove.visible = false }
        Button { text: "Twin" }
        Button { text: "Twin" }
        CheckBox { text: "Option" }
        Label { id: picked; text: "Picked: Alpha" }
        ComboBox {
            id: choice
            Accessible.name: "Choice"
            model: ["Alpha", "Beta", "Gamma"]
            onActivated: picked.text = "Picked: " + currentText
        }
        Button { text: "Open choice"; onClicked: { choice.forceActiveFocus(); choice.popup.open() } }
        TextField { Accessible.name: "Field"; width: 300 }
        TextField { Accessible.name: "Shout"; width: 300; onTextChanged: Qt.callLater(() => { text = text.toUpperCase() }) }
        TextField { Accessible.name: "Password"; width: 300; echoMode: TextInput.Password; text: "hunter2-not-real" }
    }
}
