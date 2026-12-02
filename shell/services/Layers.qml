pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The shell's sections (bar, panels) from the three layers (ADR 0028),
// in this order, a later one winning key by key:
//   system   /usr/share/simurvan/shell/settings/<section>.json   sealed
//   machine  /etc/simurvan/<section>.json                         installer, admin
//   user     ~/.config/simurvan/<section>.json                    the user's
// A missing file is skipped without a word; a file that is not JSON is
// reported once and skipped; keys starting with "//" are comments. Files
// are watched, so a saved change shows at once.
Singleton {
    id: root

    readonly property string systemDir: Quickshell.shellPath("settings")
    readonly property string machineDir: "/etc/simurvan"
    readonly property string userDir: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/simurvan"

    readonly property var bar: barSection.value
    readonly property var panels: panelsSection.value

    // One layer's file: its parsed object, or {} when missing or broken.
    component LayerFile: FileView {
        property var data: ({})
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try {
                const o = JSON.parse(text());
                data = (o && typeof o === "object" && !Array.isArray(o)) ? o : ({});
                if (data !== o)
                    console.warn("simurvan:", path, "is not a JSON object");
            } catch (e) {
                console.warn("simurvan:", path, "is not valid JSON:", e);
                data = ({});
            }
        }
        onLoadFailed: data = ({})
    }

    // One section: system, machine, user, merged in that order.
    component Section: QtObject {
        id: section
        required property string name
        readonly property var value: {
            const out = {};
            for (const layer of [system.data, machine.data, user.data])
                for (const k in layer)
                    if (!k.startsWith("//"))
                        out[k] = layer[k];
            return out;
        }
        property LayerFile system: LayerFile { path: root.systemDir + "/" + section.name + ".json" }
        property LayerFile machine: LayerFile { path: root.machineDir + "/" + section.name + ".json" }
        property LayerFile user: LayerFile { path: root.userDir + "/" + section.name + ".json" }
    }

    Section { id: barSection; name: "bar" }
    Section { id: panelsSection; name: "panels" }
}
