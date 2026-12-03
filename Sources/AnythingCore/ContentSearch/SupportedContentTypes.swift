import Darwin
import Foundation

public enum SupportedContentTypes: Sendable {
    private static let extensionMap: [String: SupportedContentCategory] = {
        var map: [String: SupportedContentCategory] = [:]

        let plainTextExtensions = [
            "txt", "text", "log", "csv", "tsv", "ini", "cfg", "conf",
            "env", "properties", "srt", "vtt"
        ]
        for ext in plainTextExtensions {
            map[ext] = .plainText
        }

        let markdownExtensions = [
            "md", "markdown", "mdown", "mkdn", "mkd", "mdx"
        ]
        for ext in markdownExtensions {
            map[ext] = .markdown
        }

        let jsonExtensions = [
            "json", "jsonl", "ndjson", "jsonc", "json5", "geojson"
        ]
        for ext in jsonExtensions {
            map[ext] = .json
        }

        map["pdf"] = .pdf

        let sourceCodeExtensions = [
            "swift", "c", "h", "m", "mm", "cpp", "cc", "cxx", "hpp", "hh", "hxx",
            "rs", "go", "zig", "s", "asm",
            "js", "mjs", "cjs", "jsx", "ts", "tsx", "mts", "cts", "vue", "svelte",
            "html", "htm", "css", "scss", "sass", "less",
            "py", "pyi", "rb", "php", "pl", "pm", "lua",
            "sh", "bash", "zsh", "fish", "ps1", "bat", "cmd", "awk", "sed",
            "java", "kt", "kts", "scala", "groovy", "gradle",
            "cs", "fs", "vb", "dart", "sql", "r", "jl",
            "ex", "exs", "erl", "hrl", "hs", "ml", "mli", "clj", "cljs", "el", "lisp", "scm",
            "nim", "v", "proto", "graphql", "gql",
            "tf", "hcl", "cmake", "make", "mk",
            "yaml", "yml", "toml", "xml", "xcconfig", "entitlements"
        ]
        for ext in sourceCodeExtensions {
            map[ext] = .sourceCode
        }

        return map
    }()

    private static let utf8ExtensionsByLength: [[([UInt8], SupportedContentCategory)]] = {
        let maxLen = extensionMap.keys.map { $0.utf8.count }.max() ?? 0
        var buckets = [[([UInt8], SupportedContentCategory)]](repeating: [], count: maxLen + 1)
        for ext in extensionMap.keys.sorted() {
            guard let category = extensionMap[ext] else { continue }
            let bytes = Array(ext.utf8)
            buckets[bytes.count].append((bytes, category))
        }
        return buckets
    }()

    static func category(forLowercasedExtensionUTF8 extUTF8: UnsafeBufferPointer<UInt8>) -> SupportedContentCategory? {
        let len = extUTF8.count
        guard len > 0, let extBase = extUTF8.baseAddress else {
            return nil
        }

        // Fall back to full String normalization if leading/trailing whitespace, leading '.',
        // uppercase ASCII, or non-ASCII bytes are present (e.g. "log.txt " -> ext "txt ").
        var needsFallback = extBase[0] <= 0x20 || extBase[len - 1] <= 0x20 || extBase[0] == 0x2E
        if !needsFallback {
            for i in 0..<len {
                let b = extBase[i]
                if b >= 0x80 || (b >= 0x41 && b <= 0x5A) {
                    needsFallback = true
                    break
                }
            }
        }
        if needsFallback {
            return category(forExtension: String(decoding: extUTF8, as: UTF8.self))
        }

        guard len < utf8ExtensionsByLength.count else {
            return nil
        }
        let candidates = utf8ExtensionsByLength[len]
        for (candidate, matchedCategory) in candidates {
            let matched = candidate.withUnsafeBufferPointer { cBuf -> Bool in
                guard let cBase = cBuf.baseAddress else { return false }
                return memcmp(extBase, cBase, len) == 0
            }
            if matched {
                return matchedCategory
            }
        }
        return nil
    }

    @inline(__always)
    static func isSupportedLowercasedUTF8(_ extUTF8: UnsafeBufferPointer<UInt8>) -> Bool {
        category(forLowercasedExtensionUTF8: extUTF8) != nil
    }

    public static func normalizeExtension(_ rawExtension: String) -> String {
        StringNormalization.normalizeExtension(rawExtension)
    }

    public static func category(forExtension ext: String) -> SupportedContentCategory? {
        let normalized = normalizeExtension(ext)
        guard !normalized.isEmpty else { return nil }
        return extensionMap[normalized]
    }

    public static func category(forFilename filename: String) -> SupportedContentCategory? {
        guard !filename.isEmpty else { return nil }
        let ext = URL(fileURLWithPath: filename).pathExtension
        return category(forExtension: ext)
    }

    public static func category(for url: URL) -> SupportedContentCategory? {
        guard !url.hasDirectoryPath else { return nil }
        return category(forExtension: url.pathExtension)
    }

    public static func category(for entry: FileEntry) -> SupportedContentCategory? {
        guard !entry.isDirectory else { return nil }
        return category(forExtension: entry.extLower)
    }

    public static func isSupported(_ entry: FileEntry) -> Bool {
        category(for: entry) != nil
    }

    public static func isSupported(extension ext: String) -> Bool {
        category(forExtension: ext) != nil
    }

    public static func isSupported(filename: String) -> Bool {
        category(forFilename: filename) != nil
    }

    public static func isSupported(url: URL) -> Bool {
        category(for: url) != nil
    }
}
