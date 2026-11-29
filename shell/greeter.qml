//@ pragma UseQApplication

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.Greetd
import qs.services
import qs.components

// Simurvan's login screen (ADR 0014). greetd runs it as the user `greeter`
// inside a minimal Hyprland (/usr/share/simurvan/hypr/greeter.lua):
//   qs -p /usr/share/simurvan/shell/greeter.qml
// A girih (Persian star-and-cross lattice) breathes behind a large clock;
// the password goes in one pill. A good password opens the lattice and
// greetd starts the desktop (/usr/lib/simurvan/session).
ShellRoot {
    id: root

    // Who can log in: /etc/passwd, uid 1000-59999, with a real shell.
    property var users: []
    property int userIndex: 0
    readonly property var user: users.length ? users[userIndex] : null

    // idle | auth | launching
    property string phase: "idle"
    property string message: ""
    property int failures: 0
    property string hostname: "simurvan"
    readonly property int motion: Theme.motion

    signal rejected

    function parseUsers(text) {
        const out = [];
        for (const line of text.split("\n")) {
            const f = line.split(":");
            if (f.length < 7)
                continue;
            const uid = parseInt(f[2]);
            if (uid < 1000 || uid >= 60000)
                continue;
            if (/(nologin|false)$/.test(f[6]))
                continue;
            const gecos = (f[4] || "").split(",")[0];
            out.push({ name: f[0], display: gecos || f[0] });
        }
        users = out;
        userIndex = 0;
    }

    function login(password) {
        if (phase !== "idle" || !user)
            return;
        if (!Greetd.available) {
            message = "The login service is not running";
            rejected();
            return;
        }
        message = "";
        phase = "auth";
        pending = password;
        Greetd.createSession(user.name);
    }
    property string pending: ""

    function fail(text) {
        failures += 1;
        message = text;
        phase = "idle";
        pending = "";
        rejected();
    }

    Connections {
        target: Greetd

        function onAuthMessage(text, error, responseRequired, echoResponse) {
            if (responseRequired) {
                Greetd.respond(root.pending);
                root.pending = "";
            } else if (error) {
                root.message = text;
            }
        }
        function onAuthFailure(text) {
            root.fail("Wrong password");
        }
        function onError(text) {
            Greetd.cancelSession();
            root.fail(text || "Could not log in");
        }
        function onReadyToLaunch() {
            root.phase = "launching";
            launchTimer.start();
        }
    }

    // The lattice opens first, then greetd gets the session: it expects the
    // greeter to quit right after launch().
    Timer {
        id: launchTimer
        interval: Math.max(1, root.motion * 2)
        onTriggered: Greetd.launch(["/usr/lib/simurvan/session"])
    }

    FileView {
        path: "/etc/passwd"
        blockLoading: true
        onLoaded: root.parseUsers(text())
    }
    FileView {
        path: "/etc/hostname"
        blockLoading: true
        printErrors: false
        onLoaded: {
            const h = text().trim();
            if (h)
                root.hostname = h;
        }
    }

    Process { id: poweroff; command: ["systemctl", "poweroff"] }
    Process { id: reboot; command: ["systemctl", "reboot"] }

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: win
            required property var modelData
            screen: modelData
            readonly property bool primary: modelData === Quickshell.screens[0]

            anchors { top: true; bottom: true; left: true; right: true }
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "simurvan-greeter"
            WlrLayershell.keyboardFocus: primary ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
            color: Theme.base

            // The lattice, drawn once per size; it only moves as a whole.
            Item {
                id: backdrop
                anchors.fill: parent
                opacity: 0
                scale: 1.06
                Component.onCompleted: {
                    opacity = 1;
                    scale = 1;
                }
                Behavior on opacity { NumberAnimation { duration: root.motion * 5; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: root.motion * 6; easing.type: Easing.OutCubic } }

                Girih {
                    id: girih
                    anchors.centerIn: parent
                    width: parent.width * 1.2
                    height: parent.height * 1.2
                    ink: Theme.accent
                    glow: Theme.turquoise
                    base: Theme.base
                    transformOrigin: Item.Center

                    // Breathing: a slow, small swell, never a distraction.
                    SequentialAnimation on scale {
                        running: root.motion > 0 && root.phase !== "launching"
                        loops: Animation.Infinite
                        NumberAnimation { from: 1.0; to: 1.025; duration: 7000; easing.type: Easing.InOutSine }
                        NumberAnimation { from: 1.025; to: 1.0; duration: 7000; easing.type: Easing.InOutSine }
                    }
                    states: State {
                        when: root.phase === "launching"
                        PropertyChanges { girih.scale: 1.35; girih.opacity: 0 }
                    }
                    transitions: Transition {
                        NumberAnimation { properties: "scale,opacity"; duration: root.motion * 2; easing.type: Easing.InCubic }
                    }
                }
            }

            Item {
                id: content
                anchors.fill: parent
                opacity: root.phase === "launching" ? 0 : 1
                Behavior on opacity { NumberAnimation { duration: root.motion * 2 } }

                Column {
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: -parent.height * 0.04
                    spacing: 0

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: Clock.time
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: Math.round(Math.min(win.width, 1920) / 14)
                        font.weight: Font.Light
                        font.letterSpacing: -2
                    }
                    Row {
                        anchors.horizontalCenter: parent.horizontalCenter
                        spacing: 12
                        Text {
                            text: Clock.dateFa
                            color: Theme.subtext
                            font.family: Theme.fontFa
                            font.pixelSize: 18
                        }
                        Text {
                            text: "·"
                            color: Theme.muted
                            font.pixelSize: 18
                        }
                        Text {
                            text: Qt.formatDate(Clock.now, "dddd d MMMM")
                            color: Theme.subtext
                            font.family: Theme.font
                            font.pixelSize: 18
                        }
                    }

                    Item { width: 1; height: 56 }

                    // Avatar: the initial in a ring that turns while checking.
                    Item {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: 96
                        height: 96
                        Rectangle {
                            id: ring
                            anchors.fill: parent
                            radius: width / 2
                            color: "transparent"
                            border.width: 2
                            border.color: root.phase === "auth" ? Theme.turquoise : Theme.accent
                            opacity: 0.9
                            Behavior on border.color { ColorAnimation { duration: root.motion } }
                        }
                        Rectangle {
                            anchors.fill: parent
                            anchors.margins: 6
                            radius: width / 2
                            color: Theme.accentSoft
                            Text {
                                anchors.centerIn: parent
                                text: root.user ? root.user.display.charAt(0).toUpperCase() : ""
                                color: Theme.accent
                                font.family: Theme.font
                                font.pixelSize: 36
                                font.weight: Font.DemiBold
                            }
                        }
                        // A short arc that circles while greetd checks.
                        Rectangle {
                            width: 10
                            height: 10
                            radius: 5
                            color: Theme.turquoise
                            visible: root.phase === "auth"
                            x: parent.width / 2 - 5 + Math.cos(spin.angle) * (parent.width / 2 - 1)
                            y: parent.height / 2 - 5 + Math.sin(spin.angle) * (parent.height / 2 - 1)
                        }
                        QtObject {
                            id: spin
                            property real angle: -Math.PI / 2
                            NumberAnimation on angle {
                                running: root.phase === "auth"
                                from: -Math.PI / 2
                                to: Math.PI * 1.5
                                duration: 900
                                loops: Animation.Infinite
                            }
                        }
                    }

                    Item { width: 1; height: 16 }

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: root.user ? root.user.display : "No user to log in"
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: 22
                        font.weight: Font.DemiBold
                    }
                    Row {
                        anchors.horizontalCenter: parent.horizontalCenter
                        spacing: 6
                        topPadding: 8
                        visible: root.users.length > 1
                        Repeater {
                            model: root.users.length
                            Rectangle {
                                required property int index
                                width: index === root.userIndex ? 16 : 6
                                height: 6
                                radius: 3
                                color: index === root.userIndex ? Theme.accent : Theme.muted
                                Behavior on width { NumberAnimation { duration: root.motion } }
                            }
                        }
                    }

                    Item { width: 1; height: 24 }

                    // The password pill.
                    Item {
                        id: pillBox
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: 340
                        height: 52

                        Rectangle {
                            id: pill
                            width: parent.width
                            height: parent.height
                            radius: height / 2
                            color: Theme.surface
                            border.width: password.activeFocus ? 2 : 1
                            border.color: root.message !== "" ? Theme.danger : (password.activeFocus ? Theme.accent : Theme.border)
                            Behavior on border.color { ColorAnimation { duration: root.motion } }

                            TextInput {
                                id: password
                                anchors.left: parent.left
                                anchors.right: go.left
                                anchors.leftMargin: 22
                                anchors.rightMargin: 10
                                anchors.verticalCenter: parent.verticalCenter
                                focus: win.primary
                                enabled: root.phase === "idle" && root.user !== null
                                echoMode: TextInput.Password
                                passwordCharacter: "●"
                                passwordMaskDelay: 0
                                color: Theme.text
                                font.family: Theme.font
                                font.pixelSize: 16
                                font.letterSpacing: 3
                                clip: true
                                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhHiddenText
                                onTextChanged: if (text !== "") root.message = ""
                                onAccepted: {
                                    const p = text;
                                    text = "";
                                    root.login(p);
                                }
                                Keys.onPressed: event => {
                                    if (root.users.length > 1 && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                                        const n = root.users.length;
                                        root.userIndex = (root.userIndex + (event.key === Qt.Key_Down ? 1 : n - 1)) % n;
                                        event.accepted = true;
                                    }
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    visible: password.text === ""
                                    text: root.phase === "auth" ? "Checking…" : "Password"
                                    color: Theme.muted
                                    font.family: Theme.font
                                    font.pixelSize: 16
                                }
                            }

                            Rectangle {
                                id: go
                                anchors.right: parent.right
                                anchors.rightMargin: 6
                                anchors.verticalCenter: parent.verticalCenter
                                width: 40
                                height: 40
                                radius: 20
                                color: password.text !== "" ? Theme.accent : Theme.raised
                                Behavior on color { ColorAnimation { duration: root.motion } }
                                Icon {
                                    anchors.centerIn: parent
                                    name: "chevron-right"
                                    size: 20
                                    color: password.text !== "" ? Theme.accentInk : Theme.muted
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: password.accepted()
                                }
                            }
                        }

                        // A wrong password shakes the pill, once.
                        SequentialAnimation {
                            id: shake
                            NumberAnimation { target: pill; property: "x"; to: -12; duration: 50 }
                            NumberAnimation { target: pill; property: "x"; to: 10; duration: 60 }
                            NumberAnimation { target: pill; property: "x"; to: -6; duration: 60 }
                            NumberAnimation { target: pill; property: "x"; to: 0; duration: 50 }
                        }
                        Connections {
                            target: root
                            function onRejected() {
                                if (root.motion > 0)
                                    shake.restart();
                                password.forceActiveFocus();
                            }
                        }
                    }

                    Item { width: 1; height: 14 }

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        height: 20
                        text: root.message
                        color: Theme.danger
                        font.family: Theme.font
                        font.pixelSize: 14
                        opacity: root.message !== "" ? 1 : 0
                        Behavior on opacity { NumberAnimation { duration: root.motion } }
                    }
                }

                // The machine's name, bottom left; power and restart, bottom right.
                Text {
                    anchors.left: parent.left
                    anchors.bottom: parent.bottom
                    anchors.margins: 28
                    text: root.hostname
                    color: Theme.muted
                    font.family: Theme.fontMono
                    font.pixelSize: 13
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 28
                    text: "S I M U R V A N"
                    color: Theme.muted
                    font.family: Theme.font
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    opacity: 0.8
                }
                Row {
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 20
                    spacing: 8
                    Repeater {
                        model: [
                            { icon: "rotate", run: () => reboot.running = true },
                            { icon: "power", run: () => poweroff.running = true }
                        ]
                        Rectangle {
                            required property var modelData
                            width: 40
                            height: 40
                            radius: 20
                            color: hover.containsMouse ? Theme.raised : "transparent"
                            Icon { anchors.centerIn: parent; name: modelData.icon; size: 18; color: Theme.subtext }
                            MouseArea {
                                id: hover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: modelData.run()
                            }
                        }
                    }
                }
            }
        }
    }
}
