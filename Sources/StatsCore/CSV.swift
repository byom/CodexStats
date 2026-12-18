import Foundation
public enum CSV {
    public static func render(_ rows: [[String]]) -> String {
        func field(_ value: String) -> String {
            let risky = value.drop(while: { $0.isWhitespace }).first.map { "=+-@".contains($0) } ?? false
            return "\"" + (risky ? "'" : "") + value.replacingOccurrences(of:"\"",with:"\"\"") + "\""
        }
        return "\u{FEFF}" + rows.map { $0.map(field).joined(separator:",") }.joined(separator:"\r\n") + "\r\n"
    }
}
