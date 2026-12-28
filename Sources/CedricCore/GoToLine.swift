import Foundation

public enum GoToLine {
    public static func parse(_ text: String) -> (line: Int, column: Int?)? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            .lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = parts.first, let line = positiveNumber(first) else { return nil }
        let column = parts.dropFirst().first { !$0.isEmpty }
        return (line, column.flatMap(positiveNumber))
    }

    private static func positiveNumber(_ part: String) -> Int? {
        var value = 0
        for (index, scalar) in part.unicodeScalars.enumerated() {
            if index == 0 && scalar == "+" { continue }
            guard scalar.properties.generalCategory == .decimalNumber,
                  let digit = Character(scalar).wholeNumberValue,
                  value <= (Int.max - digit) / 10 else { return nil }
            value = value * 10 + digit
        }
        return value > 0 ? value : nil
    }
}
