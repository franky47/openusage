import Foundation

/// The history folder: one JSONL file per UTC month, plus the one-time import from the usage log.
struct UsageHistoryFiles: Sendable {
    static let importFileName = "import-usage-log.jsonl"

    /// A development build keeps its own history, so it can't write into the real one.
    static func defaultDirectory(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> URL {
        let folder = bundleIdentifier == "com.robinebers.openusage" ? "history" : "history-dev"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenUsage/\(folder)", isDirectory: true)
    }

    let directory: URL

    func append(_ records: [UsageHistoryRecord]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        for (month, records) in Dictionary(grouping: records, by: { Self.month(of: $0.at) }) {
            var lines = Data()
            for record in records {
                lines.append(try encoder.encode(record))
                lines.append(Self.newline)
            }
            try append(lines, to: directory.appendingPathComponent("\(month).jsonl"))
        }
    }

    /// Every record since `cutoff`, oldest first. An imported point only fills the time before the app's
    /// own first point for that card and limit.
    func load(since cutoff: Date) -> [UsageHistoryRecord] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch {
            AppLog.error(.history, "history folder not readable: \(error.localizedDescription)")
            return []
        }
        let firstFile = "\(Self.month(of: cutoff)).jsonl"
        let own = names
            .filter { $0.wholeMatch(of: /\d{4}-\d{2}\.jsonl/) != nil && $0 >= firstFile }
            .flatMap(read)
        let imported = names.contains(Self.importFileName) ? read(Self.importFileName) : []

        var firstOwnPoint: [[String]: Date] = [:]
        for case .point(let point) in own {
            let key = [point.cardID, point.resource]
            firstOwnPoint[key] = min(point.at, firstOwnPoint[key] ?? point.at)
        }
        let usableImports = imported.filter {
            guard case .point(let point) = $0 else { return false }
            return point.at < firstOwnPoint[[point.cardID, point.resource]] ?? .distantFuture
        }
        var records: [UsageHistoryRecord] = []
        for record in usableImports + own where record.at >= cutoff { records.add(record) }
        return records.sorted { $0.at < $1.at }
    }

    private static let newline = UInt8(ascii: "\n")

    private static func month(of date: Date) -> String {
        String(date.ISO8601Format().prefix(7))
    }

    /// Starts on a fresh line even when an earlier write was cut short, so one bad line stays one bad line.
    private func append(_ lines: Data, to file: URL) throws {
        if !FileManager.default.fileExists(atPath: file.path) {
            try Data().write(to: file, options: .withoutOverwriting)
        }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        var data = lines
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([Self.newline]) { data.insert(Self.newline, at: 0) }
        }
        try handle.write(contentsOf: data)
    }

    private func read(_ name: String) -> [UsageHistoryRecord] {
        let data: Data
        do {
            data = try Data(contentsOf: directory.appendingPathComponent(name))
        } catch {
            AppLog.error(.history, "\(name) not readable: \(error.localizedDescription)")
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lines = data.split(separator: Self.newline)
        let records = lines.compactMap { try? decoder.decode(UsageHistoryRecord.self, from: $0) }
        if records.count < lines.count {
            AppLog.warn(.history, "\(name): skipped \(lines.count - records.count) of \(lines.count) lines that can't be read")
        }
        return records
    }
}
