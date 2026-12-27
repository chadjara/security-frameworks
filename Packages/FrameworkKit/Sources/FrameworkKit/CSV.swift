import Foundation

/// RFC 4180 CSV writing, with protection against spreadsheet formula injection.
public enum CSV {
    /// Also account for whitespace/control prefixes (spreadsheet importers may trim them)
    /// and full-width formula operators. Inspect scalars so CRLF is not one opaque grapheme.
    static let formulaStarters: Set<Unicode.Scalar> = ["=", "+", "-", "@", "＝", "＋", "－", "＠"]

    /// Quotes a field when needed and neutralizes values that a spreadsheet would run as a formula
    /// by prefixing an apostrophe.
    public static func field(_ value: String) -> String {
        var v = value
        let scalars = v.unicodeScalars
        let ignored = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(.illegalCharacters)
        let firstVisible = scalars.first(where: { !ignored.contains($0) && $0.value != 0xFEFF })
        let dangerousPrefix = scalars.first.map {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        } ?? false
        if dangerousPrefix || firstVisible.map(formulaStarters.contains) == true {
            v = "'" + v
        }
        let needsQuotes = v.unicodeScalars.contains {
            $0 == "," || $0 == "\"" || CharacterSet.controlCharacters.contains($0)
                || CharacterSet.newlines.contains($0)
        } || v.first == " " || v.last == " "
        guard needsQuotes else { return v }
        return "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    public static func line(_ fields: [String]) -> String {
        fields.map(field).joined(separator: ",")
    }

    /// A complete document with CRLF line endings.
    public static func document(header: [String], rows: [[String]]) -> String {
        ([line(header)] + rows.map(line)).joined(separator: "\r\n") + "\r\n"
    }

    /// UTF-8 with a byte-order mark so spreadsheet apps detect the encoding.
    public static func data(header: [String], rows: [[String]]) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(document(header: header, rows: rows).utf8)
    }
}
