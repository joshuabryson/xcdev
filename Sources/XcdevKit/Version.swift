import Foundation

public enum XcdevVersion {
    public static let current = "0.1.0"

    /// The version with when the binary was built (its modification date, links resolved), as
    /// `0.1.0 (built 2026-12-19 16:20 -0800)`. The version alone when the date can't be read.
    public static func line(executable: String?, timeZone: TimeZone = .current) -> String {
        guard let executable,
              let built = try? FileManager.default.attributesOfItem(
                  atPath: URL(fileURLWithPath: executable).resolvingSymlinksInPath().path)[.modificationDate] as? Date
        else { return current }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm Z"
        return "\(current) (built \(formatter.string(from: built)))"
    }
}
