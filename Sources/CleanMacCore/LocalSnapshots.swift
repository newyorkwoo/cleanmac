import Foundation

/// Time Machine's local snapshots, which count towards "System Data". They are not files, so they
/// can't go through the Trash: deleting one is permanent and goes through `tmutil`.
public enum LocalSnapshots {
    private static let tmutil = "/usr/bin/tmutil"

    /// Dates such as "2026-01-31-120000". nil when the list can't be read.
    public static func list() -> [String]? {
        let result = Shell.run(tmutil, ["listlocalsnapshotdates", "/"], timeout: 30)
        return result.ok ? parse(result.out) : nil
    }

    static func parse(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter(isDate)
    }

    /// Dates reach a root command, so nothing but digits and dashes in this exact shape passes.
    static func isDate(_ text: String) -> Bool {
        text.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}\z"#, options: .regularExpression) != nil
    }

    /// Stands in for a path in results. No such file exists, and `PathGuard` refuses it.
    static func path(for date: String) -> String { "/com.apple.TimeMachine.\(date).local" }

    /// "2026-01-31 12:00:00" for "2026-01-31-120000".
    static func displayName(for date: String) -> String {
        guard isDate(date) else { return date }
        let time = Array(date.suffix(6))
        return "\(date.prefix(10)) \(String(time[0..<2])):\(String(time[2..<4])):\(String(time[4..<6]))"
    }

    static func deleteCommand(for dates: [String]) -> String? {
        let safe = dates.filter(isDate)
        guard !safe.isEmpty else { return nil }
        return safe.map { "\(tmutil) deletelocalsnapshots \($0) >/dev/null 2>&1" }.joined(separator: "; ")
    }
}
