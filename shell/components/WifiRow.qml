import QtQuick
import qs.services

// One Wi-Fi network. Enter connects: saved and open networks at once,
// others ask for the password on the Wi-Fi page. On the network in use,
// Enter does nothing; Delete forgets a saved one.
ListRow {
    id: row
    required property var modelData
    readonly property var net: modelData

    title: net.ssid
    current: net.active
    busy: Status.wifiBusy === net.ssid
    detail: net.active ? "Connected" : Format.security(net)
    trailingIcon: net.active ? "check" : (net.security === "open" ? "" : "lock")
    leading: Component {
        WifiIcon {
            level: row.net.signal >= 67 ? 3 : row.net.signal >= 34 ? 2 : 1
            color: row.net.active ? Theme.accent : Theme.subtext
        }
    }
    onActivated: {
        if (net.active) return;
        // Saved and open networks connect at once. Enterprise and WEP need no
        // password prompt: simurvan refuses them with a clear reason, which
        // the page shows.
        if (net.known || ["open", "enterprise", "wep"].includes(net.security)) Status.connect(net.ssid);
        else { Ui.wifiTarget = net.ssid; Ui.open("wifi", Ui.page === "quick" ? "quick" : ""); }
    }
    onRemoved: if (net.known) Status.forget(net.ssid)
}
