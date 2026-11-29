import Foundation

/// Default preferences, registered once at launch so every view agrees on them.
enum Prefs {
    static func register() {
        UserDefaults.standard.register(defaults: [
            "mb.visible": true,           // Mac Monitor's item is in the menu bar
            "mb.cpu": true, "mb.gpu": true, "mb.memory": true,
            "mb.storage": true, "mb.network": true, "mb.battery": true,
            "mb.style": MenuStyle.icon.rawValue,
            "interval": 1.0,
            "watch.enabled": true,        // Process Watch (the Insights card)
            "watch.longHours": 24.0, "watch.longMB": 200.0,
            "cleanup.dailyScan": false, "cleanup.downloadsDays": 90, "cleanup.historyDays": 90,
            "history.enabled": true, "history.range": "day",
            "alerts.reclaimableGB": 10.0,
        ])
    }
}
