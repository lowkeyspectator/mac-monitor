import Foundation

/// Splits the Downloads folder into two cleanup suggestions: installers and archives, and old items.
/// Pure: the caller measures "~/Downloads/*" and hands the items in.
enum DownloadsScanner {
    /// Disk images, packages and archives are usually safe to drop once they have been used.
    static let installersRule = ScanRule(
        id: "downloads.installers", title: "Installers and archives", category: .downloads,
        paths: ["~/Downloads/*"], risk: .review, method: .trash,
        note: "Disk images, packages and archives you have probably already used.")

    /// Anything not opened or changed for a while. Installers are never listed here.
    static let oldRule = ScanRule(
        id: "downloads.old", title: "Old downloads", category: .downloads,
        paths: ["~/Downloads/*"], risk: .review, method: .trash,
        note: "Not opened or changed for a long time.")

    /// Lowercased, without the dot.
    static let installerExtensions: Set<String> = [
        "dmg", "pkg", "mpkg", "iso", "zip", "xip", "tar", "tgz", "gz", "bz2", "xz", "7z", "rar",
    ]

    /// Case-insensitive match on the last extension, so "x.tar.gz" counts through "gz".
    static func isInstaller(_ url: URL) -> Bool {
        installerExtensions.contains(url.pathExtension.lowercased())
    }

    /// Two results, installers first. An installer is never also listed as old, so the two
    /// never count the same bytes. Items are largest first; bytes is their sum.
    static func results(from items: [ScanItem], olderThanDays: Int, now: Date) -> [ScanResult] {
        let visible = items.filter { !isFinderNoise($0.url) }
        let installers = visible.filter { isInstaller($0.url) }
        let old: [ScanItem]
        if olderThanDays > 0 {
            let cutoff = Double(olderThanDays) * 86_400
            old = visible.filter { !isInstaller($0.url) && now.timeIntervalSince($0.modified) >= cutoff }
        } else {
            old = []
        }
        return [
            result(installersRule, installers, now),
            result(oldRule, old, now),
        ]
    }

    private static func isFinderNoise(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name == ".DS_Store" || name == ".localized"
    }

    private static func result(_ rule: ScanRule, _ items: [ScanItem], _ now: Date) -> ScanResult {
        let sorted = items.sorted { $0.bytes > $1.bytes }
        return ScanResult(rule: rule, items: sorted, bytes: sorted.reduce(0) { $0 + $1.bytes }, scannedAt: now)
    }
}

extension SelfTest {
    static func downloads() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func url(_ name: String) -> URL { URL(fileURLWithPath: "/x/Downloads/\(name)") }
        func item(_ name: String, bytes: UInt64 = 100, daysOld: Double) -> ScanItem {
            ScanItem(url: url(name), bytes: bytes, modified: now.addingTimeInterval(-daysOld * 86_400))
        }
        func names(_ r: ScanResult) -> [String] { r.items.map { $0.url.lastPathComponent } }

        // Recognition
        for ext in DownloadsScanner.installerExtensions {
            expect(DownloadsScanner.isInstaller(url("a.\(ext)")), "installer extension \(ext) recognised")
            expect(DownloadsScanner.isInstaller(url("a.\(ext.uppercased())")), "installer extension \(ext) recognised in upper case")
        }
        expect(DownloadsScanner.isInstaller(url("App.DMG")), "App.DMG is an installer")
        expect(DownloadsScanner.isInstaller(url("x.tar.gz")), "x.tar.gz is an installer through gz")
        expect(!DownloadsScanner.isInstaller(url("notes.txt")), "notes.txt is not an installer")
        expect(!DownloadsScanner.isInstaller(url("folder")), "a name with no extension is not an installer")
        expect(!DownloadsScanner.isInstaller(url("archive")), "archive with no extension is not an installer")
        expect(DownloadsScanner.installerExtensions.count == 13, "installer extension set has 13 entries")

        // Routing between the two results
        var r = DownloadsScanner.results(from: [item("fresh.dmg", daysOld: 1)], olderThanDays: 90, now: now)
        expect(names(r[0]) == ["fresh.dmg"], "fresh dmg lands in installers")
        expect(r[1].items.isEmpty, "fresh dmg is not old")

        r = DownloadsScanner.results(from: [item("old.zip", daysOld: 200)], olderThanDays: 90, now: now)
        expect(names(r[0]) == ["old.zip"], "200-day zip lands in installers")
        expect(r[1].items.isEmpty, "200-day zip never lands in old")

        r = DownloadsScanner.results(from: [item("old.pdf", daysOld: 200)], olderThanDays: 90, now: now)
        expect(r[0].items.isEmpty, "200-day pdf is not an installer")
        expect(names(r[1]) == ["old.pdf"], "200-day pdf lands in old")

        r = DownloadsScanner.results(from: [item("new.pdf", daysOld: 10)], olderThanDays: 90, now: now)
        expect(r[0].items.isEmpty && r[1].items.isEmpty, "10-day pdf lands in neither")

        r = DownloadsScanner.results(from: [item("edge.pdf", daysOld: 90)], olderThanDays: 90, now: now)
        expect(names(r[1]) == ["edge.pdf"], "exactly 90 days old counts as old")

        r = DownloadsScanner.results(from: [item("ancient.pdf", daysOld: 1000)], olderThanDays: 0, now: now)
        expect(r[1].items.isEmpty && r[1].bytes == 0, "olderThanDays 0 gives an empty old result")

        r = DownloadsScanner.results(from: [item(".DS_Store", daysOld: 200), item(".localized", daysOld: 1)],
                                     olderThanDays: 90, now: now)
        expect(r[0].items.isEmpty && r[1].items.isEmpty, ".DS_Store and .localized are in neither result")

        // Sorting and sums
        let sized = [item("a.pdf", bytes: 10, daysOld: 200), item("b.pdf", bytes: 300, daysOld: 200),
                     item("c.pdf", bytes: 20, daysOld: 200), item("i1.dmg", bytes: 7, daysOld: 1),
                     item("i2.dmg", bytes: 50, daysOld: 1)]
        r = DownloadsScanner.results(from: sized, olderThanDays: 90, now: now)
        expect(names(r[1]) == ["b.pdf", "c.pdf", "a.pdf"], "old items are largest first")
        expect(r[1].bytes == 330, "old bytes equal the sum")
        expect(names(r[0]) == ["i2.dmg", "i1.dmg"], "installers are largest first")
        expect(r[0].bytes == 57, "installer bytes equal the sum")

        // Empty input and rule metadata
        r = DownloadsScanner.results(from: [], olderThanDays: 90, now: now)
        expect(r.count == 2, "empty input gives two results")
        expect(r.allSatisfy { $0.items.isEmpty && $0.bytes == 0 }, "empty input gives empty results")
        expect(r[0].rule.id == "downloads.installers" && r[1].rule.id == "downloads.old", "result order is installers, then old")
        expect(r[0].rule.id != r[1].rule.id, "the two rule ids differ")
        expect(r.allSatisfy { $0.scannedAt == now }, "results carry scannedAt")
        for rule in [DownloadsScanner.installersRule, DownloadsScanner.oldRule] {
            expect(rule.category == .downloads, "\(rule.id) is in the downloads category")
            expect(rule.risk == .review, "\(rule.id) is review risk")
            expect(rule.method == .trash, "\(rule.id) moves to the Trash")
            expect(rule.paths == ["~/Downloads/*"], "\(rule.id) measures ~/Downloads/*")
        }
    }
}
