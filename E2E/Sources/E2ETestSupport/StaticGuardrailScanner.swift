import Foundation

public struct GuardrailFinding: Sendable, Equatable {
    public let file: String
    public let line: Int
    public let match: String
}

public enum StaticGuardrailScanner {
    public static let spotlightBannedTerms: [String] = [
        "mdfind",
        "mdls",
        "NSMetadataQuery",
        "CoreSpotlight",
        "CSearchableIndex",
        "MDItem",
        "MDQuery"
    ]

    public static let forbiddenHexTerms: [String] = [
        "f6f5f0",
        "fbfaf7",
        "e6e3da",
        "27584f"
    ]

    public static let forbiddenBloatTerms: [String] = [
        "OpenAI",
        "ChatGPT",
        "Anthropic",
        "ClipboardHistory",
        "VNRecognizeTextRequest",
        "TranslationService",
        "CalculatorEngine",
        "OCRService"
    ]

    private static let forbiddenFloatTriplets: [(name: String, tokens: [String])] = [
        ("rgb(0.965,0.961,0.941)", ["0.965", "0.961", "0.941"]),
        ("rgb(0.984,0.980,0.969)", ["0.984", "0.980", "0.969"]),
        ("rgb(0.902,0.890,0.855)", ["0.902", "0.890", "0.855"]),
        ("rgb(0.153,0.345,0.310)", ["0.153", "0.345", "0.310"])
    ]

    private static let forbiddenIntTriplets: [(name: String, r: Int, g: Int, b: Int)] = [
        ("srgb(246,245,240)", 246, 245, 240),
        ("srgb(251,250,247)", 251, 250, 247),
        ("srgb(230,227,218)", 230, 227, 218),
        ("srgb(39,88,79)", 39, 88, 79)
    ]

    public static func sourceFiles(under rootURL: URL, subdirectories: [String] = ["Sources"], includePackageManifest: Bool = true) -> [URL] {
        var results: [URL] = []
        let fm = FileManager.default
        if includePackageManifest {
            let pkg = rootURL.appendingPathComponent("Package.swift")
            if fm.fileExists(atPath: pkg.path) {
                results.append(pkg)
            }
        }
        for sub in subdirectories {
            let dir = rootURL.appendingPathComponent(sub, isDirectory: true)
            guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else {
                continue
            }
            for case let fileURL as URL in enumerator {
                if fileURL.pathExtension.lowercased() == "swift" {
                    results.append(fileURL)
                }
            }
        }
        return results
    }

    public static func scanForSpotlightAPIs(repoRoot: URL) throws -> [GuardrailFinding] {
        let files = sourceFiles(under: repoRoot, subdirectories: ["Sources", "Packaging"], includePackageManifest: true)
        return try scanWordBoundaries(files: files, terms: spotlightBannedTerms, repoRoot: repoRoot)
    }

    public static func scanForForbiddenColors(repoRoot: URL) throws -> [GuardrailFinding] {
        let files = sourceFiles(under: repoRoot, subdirectories: ["Sources"], includePackageManifest: false)
        var findings: [GuardrailFinding] = []
        let floatPatterns = [
            "246.0 / 255", "246 / 255", "0.9647",
            "251.0 / 255", "251 / 255", "0.9843",
            "230.0 / 255", "230 / 255", "0.9019",
            "39.0 / 255", "39 / 255", "0.1529"
        ]

        let intTripletRegexes: [(String, NSRegularExpression)] = try forbiddenIntTriplets.map { item in
            let pattern = "\\b\(item.r)\\s*,\\s*\(item.g)\\s*,\\s*\(item.b)\\b"
            return (item.name, try NSRegularExpression(pattern: pattern))
        }
        let colorCallRegex = try NSRegularExpression(pattern: "(?:\\bNSColor|\\bColor|\\bsrgb)\\s*\\(")

        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let relPath = relativePath(file, to: repoRoot)
            let lines = text.components(separatedBy: .newlines)

            var foundLines = Set<Int>()
            for (idx, line) in lines.enumerated() {
                let lineNum = idx + 1
                let lower = line.lowercased()
                for hex in forbiddenHexTerms where lower.contains(hex) {
                    findings.append(GuardrailFinding(file: relPath, line: lineNum, match: hex))
                    foundLines.insert(lineNum)
                }
                for fp in floatPatterns where lower.contains(fp) {
                    findings.append(GuardrailFinding(file: relPath, line: lineNum, match: fp))
                    foundLines.insert(lineNum)
                }
            }

            // Scan single-line and multi-line Color(...), NSColor(...), and srgb(...) expressions
            let stripped = stripSwiftCommentsPreservingNewlines(text)
            let nsStripped = stripped as NSString
            let matches = colorCallRegex.matches(in: stripped, range: NSRange(location: 0, length: nsStripped.length))
            for m in matches {
                guard let openParenRange = Range(NSRange(location: m.range.location + m.range.length - 1, length: 1), in: stripped) else {
                    continue
                }
                let lineNum = lineNumber(at: openParenRange.lowerBound, in: stripped)
                if foundLines.contains(lineNum) {
                    continue
                }
                let block = extractBalancedParenBlock(in: stripped, openingParenIndex: openParenRange.lowerBound)
                let collapsed = collapseWhitespace(block)

                var matchedToken: String?

                // Check 3-decimal float triplets inside Color/NSColor calls
                for triplet in forbiddenFloatTriplets {
                    if triplet.tokens.allSatisfy({ collapsed.contains($0) }) {
                        matchedToken = triplet.name
                        break
                    }
                }

                // Check integer RGB triplets such as srgb(246, 245, 240)
                if matchedToken == nil {
                    let nsCollapsed = collapsed as NSString
                    let fullRange = NSRange(location: 0, length: nsCollapsed.length)
                    for (name, regex) in intTripletRegexes where regex.firstMatch(in: collapsed, range: fullRange) != nil {
                        matchedToken = name
                        break
                    }
                }

                // Evaluate numeric RGB components (both normalized floats and N / 255 expressions)
                if matchedToken == nil, let evaluatedHex = evaluateRGBColorCallHex(collapsed),
                   forbiddenHexTerms.contains(evaluatedHex) {
                    matchedToken = evaluatedHex
                }

                if let matchedToken {
                    findings.append(GuardrailFinding(file: relPath, line: lineNum, match: matchedToken))
                    foundLines.insert(lineNum)
                }
            }
        }
        return findings
    }

    public static func scanForNonFileSearchBloat(repoRoot: URL) throws -> [GuardrailFinding] {
        let files = sourceFiles(under: repoRoot, subdirectories: ["Sources"], includePackageManifest: true)
        return try scanWordBoundaries(files: files, terms: forbiddenBloatTerms, repoRoot: repoRoot)
    }

    public static func scanSearchViewsForFocusCompliance(repoRoot: URL) throws -> (hasFocusSuppression: Bool, outerFocusShadowFindings: [GuardrailFinding]) {
        let files = sourceFiles(under: repoRoot, subdirectories: ["Sources/AnythingUI"], includePackageManifest: false)
        var shadowFindings: [GuardrailFinding] = []
        var strippedByFile: [(url: URL, stripped: String)] = []

        let suppressionRegex = try NSRegularExpression(pattern: "\\.focusEffectDisabled\\s*\\(|focusRingType\\s*=\\s*\\.none")
        let shadowCallRegex = try NSRegularExpression(pattern: "\\.shadow\\s*\\(")

        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let stripped = stripSwiftCommentsPreservingNewlines(text)
            strippedByFile.append((file, stripped))

            let relPath = relativePath(file, to: repoRoot)
            let nsStripped = stripped as NSString
            let shadowMatches = shadowCallRegex.matches(in: stripped, range: NSRange(location: 0, length: nsStripped.length))
            for m in shadowMatches {
                guard let callStart = Range(m.range, in: stripped)?.lowerBound else { continue }
                let openIndex = stripped.index(before: Range(m.range, in: stripped)!.upperBound)
                let block = extractBalancedParenBlock(in: stripped, openingParenIndex: openIndex)
                let lowerBlock = block.lowercased()
                if lowerBlock.contains("focus") || lowerBlock.contains("accent") {
                    let lineNum = lineNumber(at: callStart, in: stripped)
                    let callPrefix = String(stripped[callStart..<openIndex])
                    let summary = collapseWhitespace(callPrefix + block)
                    shadowFindings.append(GuardrailFinding(file: relPath, line: lineNum, match: summary))
                }
            }
        }

        let inputViewFiles = strippedByFile.filter { entry in
            entry.stripped.contains("TextField")
                || entry.stripped.contains("NSSearchField")
                || entry.stripped.contains("NSTextField")
        }
        let searchNamedInputFiles = inputViewFiles.filter {
            $0.url.lastPathComponent.localizedCaseInsensitiveContains("Search")
        }
        let targetFiles: [(url: URL, stripped: String)]
        if !searchNamedInputFiles.isEmpty {
            targetFiles = searchNamedInputFiles
        } else if !inputViewFiles.isEmpty {
            targetFiles = inputViewFiles
        } else {
            targetFiles = strippedByFile
        }

        let hasSuppression = targetFiles.contains { entry in
            let ns = entry.stripped as NSString
            return suppressionRegex.firstMatch(in: entry.stripped, range: NSRange(location: 0, length: ns.length)) != nil
        }

        return (hasSuppression, shadowFindings)
    }

    private static func stripSwiftCommentsPreservingNewlines(_ source: String) -> String {
        var result = ""
        result.reserveCapacity(source.count)

        var i = source.startIndex
        let end = source.endIndex
        var blockCommentDepth = 0
        var inLineComment = false
        var inString = false
        var escaped = false

        while i < end {
            let c = source[i]
            let nextIdx = source.index(after: i)
            let nextChar: Character? = nextIdx < end ? source[nextIdx] : nil

            if inLineComment {
                if c == "\n" {
                    inLineComment = false
                    result.append("\n")
                }
                i = nextIdx
                continue
            }

            if blockCommentDepth > 0 {
                if c == "/" && nextChar == "*" {
                    blockCommentDepth += 1
                    i = source.index(after: nextIdx)
                    continue
                }
                if c == "*" && nextChar == "/" {
                    blockCommentDepth -= 1
                    i = source.index(after: nextIdx)
                    continue
                }
                if c == "\n" {
                    result.append("\n")
                }
                i = nextIdx
                continue
            }

            if inString {
                result.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i = nextIdx
                continue
            }

            if c == "\"" {
                inString = true
                result.append(c)
                i = nextIdx
                continue
            }

            if c == "/" && nextChar == "/" {
                inLineComment = true
                i = source.index(after: nextIdx)
                continue
            }

            if c == "/" && nextChar == "*" {
                blockCommentDepth = 1
                i = source.index(after: nextIdx)
                continue
            }

            result.append(c)
            i = nextIdx
        }

        return result
    }

    private static func extractBalancedParenBlock(in source: String, openingParenIndex: String.Index) -> String {
        var depth = 0
        var i = openingParenIndex
        var inString = false
        var escaped = false

        while i < source.endIndex {
            let c = source[i]
            if inString {
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
            } else {
                if c == "\"" {
                    inString = true
                } else if c == "(" {
                    depth += 1
                } else if c == ")" {
                    depth -= 1
                    if depth == 0 {
                        let end = source.index(after: i)
                        return String(source[openingParenIndex..<end])
                    }
                }
            }
            i = source.index(after: i)
        }
        return String(source[openingParenIndex..<source.endIndex])
    }

    private static func lineNumber(at index: String.Index, in text: String) -> Int {
        var count = 1
        for c in text[..<index] where c == "\n" {
            count += 1
        }
        return count
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func evaluateRGBColorCallHex(_ collapsedCall: String) -> String? {
        guard collapsedCall.hasPrefix("("), collapsedCall.hasSuffix(")") else { return nil }
        let inner = String(collapsedCall.dropFirst().dropLast())
        let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }

        if let redExpr = labeledValue(for: ["red", "srgbRed"], in: parts),
           let greenExpr = labeledValue(for: ["green"], in: parts),
           let blueExpr = labeledValue(for: ["blue"], in: parts),
           let r = evaluateNormalizedComponent(redExpr),
           let g = evaluateNormalizedComponent(greenExpr),
           let b = evaluateNormalizedComponent(blueExpr) {
            return String(format: "%02x%02x%02x", r, g, b)
        }

        // Positional srgb(r, g, b[, alpha: ...])
        if parts.count >= 3,
           !parts[0].contains(":"),
           !parts[1].contains(":"),
           !parts[2].contains(":"),
           let r = evaluateRGBByteOrNormalized(parts[0]),
           let g = evaluateRGBByteOrNormalized(parts[1]),
           let b = evaluateRGBByteOrNormalized(parts[2]) {
            return String(format: "%02x%02x%02x", r, g, b)
        }

        return nil
    }

    private static func labeledValue(for labels: [String], in parts: [String]) -> String? {
        for part in parts {
            for label in labels {
                let prefix = label + ":"
                if part.hasPrefix(prefix) {
                    return part.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return nil
    }

    private static func evaluateNormalizedComponent(_ expr: String) -> Int? {
        let cleaned = expr.replacingOccurrences(of: " ", with: "")
        if cleaned.contains("/") {
            let divParts = cleaned.split(separator: "/")
            guard divParts.count == 2,
                  let num = Double(divParts[0]),
                  let den = Double(divParts[1]),
                  den > 0 else {
                return nil
            }
            let v = num / den
            guard (0.0...1.0).contains(v) else { return nil }
            return Int((v * 255.0).rounded())
        }
        guard let v = Double(cleaned), (0.0...1.0).contains(v) else { return nil }
        return Int((v * 255.0).rounded())
    }

    private static func evaluateRGBByteOrNormalized(_ expr: String) -> Int? {
        let cleaned = expr.replacingOccurrences(of: " ", with: "")
        if let intVal = Int(cleaned), (0...255).contains(intVal) {
            return intVal
        }
        return evaluateNormalizedComponent(expr)
    }

    private static func scanWordBoundaries(files: [URL], terms: [String], repoRoot: URL) throws -> [GuardrailFinding] {
        var findings: [GuardrailFinding] = []
        let regexes = try terms.map { term in
            (term, try NSRegularExpression(pattern: "\\b\(NSRegularExpression.escapedPattern(for: term))\\b"))
        }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let lines = text.components(separatedBy: .newlines)
            for (idx, line) in lines.enumerated() {
                let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
                for (term, regex) in regexes {
                    if regex.firstMatch(in: line, range: nsRange) != nil {
                        findings.append(GuardrailFinding(file: relativePath(file, to: repoRoot), line: idx + 1, match: term))
                    }
                }
            }
        }
        return findings
    }

    private static func relativePath(_ file: URL, to root: URL) -> String {
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        if file.path.hasPrefix(prefix) {
            return String(file.path.dropFirst(prefix.count))
        }
        return file.path
    }
}
