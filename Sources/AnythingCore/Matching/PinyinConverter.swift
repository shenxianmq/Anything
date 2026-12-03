import Foundation

public struct PinyinConversionResult: Sendable, Equatable {
    public let initials: String
    public let full: String

    public init(initials: String, full: String) {
        self.initials = initials
        self.full = full
    }
}

public final class PinyinConverter: Sendable {
    public static let shared = PinyinConverter()

    private enum PrevASCIIKind {
        case none
        case lower
        case upper
        case digit
        case cjk
    }

    private final class TokenizerBox: @unchecked Sendable {
        let tokenizer: CFStringTokenizer

        init() {
            self.tokenizer = CFStringTokenizerCreate(
                kCFAllocatorDefault,
                "" as CFString,
                CFRangeMake(0, 0),
                kCFStringTokenizerUnitWord,
                Locale(identifier: "zh_CN") as CFLocale
            )
        }
    }

    private struct CacheState: Sendable {
        var scalarCache: [UInt32: String] = [:]
        var wordCache: [String: [String]] = [:]
        let tokenizerBox = TokenizerBox()
    }

    private let lock = NSLock()
    private nonisolated(unsafe) var state = CacheState()

    public init() {}

    public func convert(_ input: String) -> PinyinConversionResult {
        guard !input.isEmpty else {
            return PinyinConversionResult(initials: "", full: "")
        }

        if input.utf8.allSatisfy({ $0 < 0x80 }) {
            return convertPureASCII(input)
        }

        return autoreleasepool {
            let normalizedInput = input.precomposedStringWithCanonicalMapping
            var initials = String()
            var full = String()
            initials.reserveCapacity(normalizedInput.unicodeScalars.count)
            full.reserveCapacity(normalizedInput.unicodeScalars.count * 3)

            let scalars = Array(normalizedInput.unicodeScalars)
            var prevKind: PrevASCIIKind = .none
            var index = 0

            while index < scalars.count {
                let scalar = scalars[index]
                let value = scalar.value

                if value < 0x80 {
                    let byte = UInt8(value)
                    let nextByte: UInt8? = (index + 1 < scalars.count && scalars[index + 1].value < 0x80)
                        ? UInt8(scalars[index + 1].value)
                        : nil
                    processASCIIByte(
                        byte,
                        nextByte: nextByte,
                        prevKind: &prevKind,
                        initials: &initials,
                        full: &full
                    )
                    index += 1
                } else if Self.isCJKScalar(value) {
                    var end = index + 1
                    while end < scalars.count && Self.isCJKScalar(scalars[end].value) {
                        end += 1
                    }
                    var cjkRun = String()
                    cjkRun.unicodeScalars.append(contentsOf: scalars[index..<end])

                    let syllables = convertCJKRun(cjkRun)
                    for syllable in syllables {
                        guard let firstByte = syllable.utf8.first,
                              firstByte >= UInt8(ascii: "a"),
                              firstByte <= UInt8(ascii: "z") else {
                            continue
                        }
                        full.append(syllable)
                        initials.append(Character(UnicodeScalar(firstByte)))
                    }
                    prevKind = .cjk
                    index = end
                } else {
                    let category = scalar.properties.generalCategory
                    if category == .nonspacingMark || category == .spacingMark || category == .enclosingMark {
                        index += 1
                        continue
                    }
                    let folded = String(scalar).folding(options: .diacriticInsensitive, locale: nil)
                    let foldedBytes = Array(folded.utf8)
                    if foldedBytes.contains(where: { Self.isASCIIAlphanumeric($0) }) {
                        for (offset, byte) in foldedBytes.enumerated() where byte < 0x80 {
                            let next = (offset + 1 < foldedBytes.count) ? foldedBytes[offset + 1] : nil
                            processASCIIByte(
                                byte,
                                nextByte: next,
                                prevKind: &prevKind,
                                initials: &initials,
                                full: &full
                            )
                        }
                    } else {
                        prevKind = .none
                    }
                    index += 1
                }
            }

            return PinyinConversionResult(initials: initials, full: full)
        }
    }

    // MARK: - ASCII Fast Path

    private func convertPureASCII(_ input: String) -> PinyinConversionResult {
        var initials = String()
        var full = String()
        initials.reserveCapacity(input.utf8.count / 2 + 1)
        full.reserveCapacity(input.utf8.count)

        var prevKind: PrevASCIIKind = .none

        let processBytes: (UnsafeBufferPointer<UInt8>) -> Void = { buffer in
            let count = buffer.count
            for i in 0..<count {
                let nextByte: UInt8? = (i + 1 < count) ? buffer[i + 1] : nil
                self.processASCIIByte(
                    buffer[i],
                    nextByte: nextByte,
                    prevKind: &prevKind,
                    initials: &initials,
                    full: &full
                )
            }
        }

        let handled = input.utf8.withContiguousStorageIfAvailable { buffer in
            processBytes(buffer)
            return true
        }
        if handled != true {
            let bytes = Array(input.utf8)
            bytes.withUnsafeBufferPointer(processBytes)
        }

        return PinyinConversionResult(initials: initials, full: full)
    }

    @inline(__always)
    private func processASCIIByte(
        _ byte: UInt8,
        nextByte: UInt8?,
        prevKind: inout PrevASCIIKind,
        initials: inout String,
        full: inout String
    ) {
        if byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z") {
            let ch = Character(UnicodeScalar(byte))
            full.append(ch)
            if prevKind == .none || prevKind == .digit || prevKind == .cjk {
                initials.append(ch)
            }
            prevKind = .lower
        } else if byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") {
            let lowerByte = byte &+ 32
            let ch = Character(UnicodeScalar(lowerByte))
            full.append(ch)
            let isNextLower = nextByte.map { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") } ?? false
            let isBoundary: Bool
            switch prevKind {
            case .none, .digit, .cjk, .lower:
                isBoundary = true
            case .upper:
                isBoundary = isNextLower
            }
            if isBoundary {
                initials.append(ch)
            }
            prevKind = .upper
        } else if byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") {
            let ch = Character(UnicodeScalar(byte))
            full.append(ch)
            initials.append(ch)
            prevKind = .digit
        } else {
            prevKind = .none
        }
    }

    @inline(__always)
    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
            || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
            || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
    }

    @inline(__always)
    private static func isCJKScalar(_ value: UInt32) -> Bool {
        (value >= 0x4E00 && value <= 0x9FFF)
            || (value >= 0x3400 && value <= 0x4DBF)
            || (value >= 0xF900 && value <= 0xFAFF)
            || (value >= 0x20000 && value <= 0x2FA1F)
            || value == 0x3007
    }

    // MARK: - CJK Tokenization & Polyphone Resolution

    private func convertCJKRun(_ run: String) -> [String] {
        lock.withLock {
            autoreleasepool {
                let tokenizer = state.tokenizerBox.tokenizer
                let nsRun = run as NSString
                CFStringTokenizerSetString(tokenizer, run as CFString, CFRangeMake(0, nsRun.length))

                var result: [String] = []
                result.reserveCapacity(run.unicodeScalars.count)

                while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
                    let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                    guard range.location != kCFNotFound, range.length > 0 else { continue }
                    let token = nsRun.substring(with: NSRange(location: range.location, length: range.length))

                    if let cached = state.wordCache[token] {
                        result.append(contentsOf: cached)
                        continue
                    }

                    let tokenSyllables: [String]
                    if let rawLatin = CFStringTokenizerCopyCurrentTokenAttribute(
                        tokenizer,
                        kCFStringTokenizerAttributeLatinTranscription
                    ) as? String {
                        let mutableLatin = NSMutableString(string: rawLatin)
                        CFStringTransform(mutableLatin, nil, kCFStringTransformStripCombiningMarks, false)
                        let cleanedLatin = Self.cleanLatinTranscription(mutableLatin as String)
                        let tokenScalars = Array(token.unicodeScalars)
                        if tokenScalars.count == 1 {
                            if !cleanedLatin.isEmpty {
                                tokenSyllables = [cleanedLatin]
                            } else if let scalarFallback = scalarPinyinLocked(tokenScalars[0]) {
                                tokenSyllables = [scalarFallback]
                            } else {
                                tokenSyllables = []
                            }
                        } else if let split = splitConcatenatedLatinLocked(cleanedLatin, scalars: tokenScalars) {
                            tokenSyllables = split
                        } else {
                            tokenSyllables = tokenScalars.compactMap { scalarPinyinLocked($0) }
                        }
                    } else {
                        tokenSyllables = token.unicodeScalars.compactMap { scalarPinyinLocked($0) }
                    }

                    if state.wordCache.count > 50_000 {
                        state.wordCache.removeAll(keepingCapacity: true)
                    }
                    state.wordCache[token] = tokenSyllables
                    result.append(contentsOf: tokenSyllables)
                }

                return result
            }
        }
    }

    private func scalarPinyinLocked(_ scalar: UnicodeScalar) -> String? {
        if let cached = state.scalarCache[scalar.value] {
            return cached.isEmpty ? nil : cached
        }

        let mutable = NSMutableString(string: String(scalar))
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let cleaned = Self.cleanLatinTranscription(mutable as String)

        if state.scalarCache.count > 30_000 {
            state.scalarCache.removeAll(keepingCapacity: true)
        }
        state.scalarCache[scalar.value] = cleaned
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func cleanLatinTranscription(_ raw: String) -> String {
        var output = String()
        output.reserveCapacity(raw.utf8.count)
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v >= 0x61 && v <= 0x7A {
                output.unicodeScalars.append(scalar)
            } else if v >= 0x41 && v <= 0x5A {
                output.unicodeScalars.append(UnicodeScalar(v + 32)!)
            } else if v == 0xFC || v == 0xDC {
                output.append("v")
            }
        }
        return output
    }

    private func splitConcatenatedLatinLocked(_ latin: String, scalars: [UnicodeScalar]) -> [String]? {
        let charCount = scalars.count
        let bytes = Array(latin.utf8)
        let len = bytes.count
        guard charCount > 0, len >= charCount else { return nil }

        let hints: [String] = scalars.map { scalarPinyinLocked($0) ?? "" }

        // dp[step][endIndex] = best score splitting bytes[0..<endIndex] into `step` valid syllables
        let negInf = Int.min / 4
        var dp = Array(repeating: Array(repeating: negInf, count: len + 1), count: charCount + 1)
        var back = Array(repeating: Array(repeating: -1, count: len + 1), count: charCount + 1)
        dp[0][0] = 0

        for step in 1...charCount {
            let hint = hints[step - 1]
            let hintFirst = hint.utf8.first
            let minStart = step - 1
            let maxStart = len - (charCount - step + 1)
            guard minStart <= maxStart else { return nil }

            for start in minStart...maxStart {
                let prevScore = dp[step - 1][start]
                guard prevScore > negInf else { continue }

                let maxEnd = min(len - (charCount - step), start + 6)
                guard start < maxEnd else { continue }

                for end in (start + 1)...maxEnd {
                    let candidate = String(decoding: bytes[start..<end], as: UTF8.self)
                    guard Self.mandarinSyllables.contains(candidate) else { continue }

                    var bonus = 1
                    if candidate == hint {
                        bonus = 10
                    } else if let hf = hintFirst, candidate.utf8.first == hf {
                        bonus = 3
                    }

                    let candidateScore = prevScore + bonus
                    if candidateScore > dp[step][end] {
                        dp[step][end] = candidateScore
                        back[step][end] = start
                    }
                }
            }
        }

        guard dp[charCount][len] > negInf else { return nil }

        var parts = Array(repeating: "", count: charCount)
        var cursor = len
        for step in stride(from: charCount, through: 1, by: -1) {
            let start = back[step][cursor]
            guard start >= 0 else { return nil }
            parts[step - 1] = String(decoding: bytes[start..<cursor], as: UTF8.self)
            cursor = start
        }
        return parts
    }

    private static let mandarinSyllables: Set<String> = [
        "a", "ai", "an", "ang", "ao",
        "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biao", "bie", "bin", "bing", "bo", "bu",
        "ca", "cai", "can", "cang", "cao", "ce", "cei", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo", "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo",
        "da", "dai", "dan", "dang", "dao", "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding", "diu", "dong", "dou", "du", "duan", "dui", "dun", "duo",
        "e", "ei", "en", "eng", "er",
        "fa", "fan", "fang", "fei", "fen", "feng", "fiao", "fo", "fou", "fu",
        "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo",
        "ha", "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hm", "hng", "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui", "hun", "huo",
        "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun",
        "ka", "kai", "kan", "kang", "kao", "ke", "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo",
        "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao", "lie", "lin", "ling", "liu", "lo", "long", "lou", "lu", "luan", "lue", "lun", "luo", "lv", "lve",
        "m", "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian", "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu",
        "n", "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen", "neng", "ng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu", "nong", "nou", "nu", "nuan", "nue", "nun", "nuo", "nv", "nve",
        "o", "ou",
        "pa", "pai", "pan", "pang", "pao", "pei", "pen", "peng", "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu",
        "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong", "qiu", "qu", "quan", "que", "qun",
        "r", "ran", "rang", "rao", "re", "ren", "reng", "ri", "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo",
        "sa", "sai", "san", "sang", "sao", "se", "sei", "sen", "seng", "sha", "shai", "shan", "shang", "shao", "she", "shei", "shen", "sheng", "shi", "shou", "shu", "shua", "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si", "song", "sou", "su", "suan", "sui", "sun", "suo",
        "ta", "tai", "tan", "tang", "tao", "te", "tei", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou", "tu", "tuan", "tui", "tun", "tuo",
        "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu",
        "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan", "xue", "xun",
        "ya", "yai", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you", "yu", "yuan", "yue", "yun",
        "za", "zai", "zan", "zang", "zao", "ze", "zei", "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng", "zhi", "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo", "zi", "zong", "zou", "zu", "zuan", "zui", "zun", "zuo"
    ]
}
