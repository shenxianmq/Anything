import Foundation

enum StringNormalization {
    @inline(__always)
    static func isPureASCII(_ value: String) -> Bool {
        value.utf8.allSatisfy { $0 < 0x80 }
    }

    @inline(__always)
    static func precomposed(_ value: String) -> String {
        if isPureASCII(value) {
            return value
        }
        return value.precomposedStringWithCanonicalMapping
    }

    @inline(__always)
    static func precomposedLower(_ value: String) -> String {
        var isASCII = true
        var hasASCIIUpper = false
        for byte in value.utf8 {
            if byte >= 0x80 {
                isASCII = false
                break
            }
            if byte >= 0x41 && byte <= 0x5A {
                hasASCIIUpper = true
            }
        }
        if isASCII {
            return hasASCIIUpper ? value.lowercased() : value
        }
        return value.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func normalizeExtension(_ rawExtension: String) -> String {
        var cleaned = precomposedLower(rawExtension.trimmingCharacters(in: .whitespacesAndNewlines))
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
