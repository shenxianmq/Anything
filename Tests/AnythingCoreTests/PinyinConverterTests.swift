import Foundation
import XCTest
@testable import AnythingCore

final class PinyinConverterTests: XCTestCase {
    private let converter = PinyinConverter.shared

    func testPureASCIIFastPathAndCamelCaseBoundaries() {
        let empty = converter.convert("")
        XCTAssertEqual(empty, PinyinConversionResult(initials: "", full: ""))

        let readme = converter.convert("README.md")
        XCTAssertEqual(readme.initials, "rm")
        XCTAssertEqual(readme.full, "readmemd")

        let camel = converter.convert("Anything.swift")
        XCTAssertEqual(camel.initials, "as")
        XCTAssertEqual(camel.full, "anythingswift")

        let acronym = converter.convert("XMLParser_2026")
        XCTAssertEqual(acronym.initials, "xp2026")
        XCTAssertEqual(acronym.full, "xmlparser2026")

        let snake = converter.convert("hello_world-test.swift")
        XCTAssertEqual(snake.initials, "hwts")
        XCTAssertEqual(snake.full, "helloworldtestswift")
    }

    func testPolyphoneDisambiguation() {
        let cases: [(input: String, initials: String, full: String)] = [
            ("银行", "yh", "yinhang"),
            ("行走", "xz", "xingzou"),
            ("重庆", "cq", "chongqing"),
            ("重要", "zy", "zhongyao"),
            ("长城", "cc", "changcheng"),
            ("长度", "cd", "changdu"),
            ("音乐", "yy", "yinyue"),
            ("快乐", "kl", "kuaile"),
            ("会计", "kj", "kuaiji"),
            ("西安", "xa", "xian"),
            ("方案", "fa", "fangan"),
            ("长安", "ca", "changan"),
            ("女儿", "ne", "nver"),
            ("旅游", "ly", "lvyou")
        ]

        for testCase in cases {
            let result = converter.convert(testCase.input)
            XCTAssertEqual(result.initials, testCase.initials, "Initials mismatch for \(testCase.input)")
            XCTAssertEqual(result.full, testCase.full, "Full pinyin mismatch for \(testCase.input)")
        }
    }

    func testMixedASCIIAndChineseFilenames() {
        let doc = converter.convert("项目需求文档_v2.md")
        XCTAssertEqual(doc.initials, "xmxqwdv2m")
        XCTAssertEqual(doc.full, "xiangmuxuqiuwendangv2md")

        let spec = converter.convert("Anything设计规范")
        XCTAssertEqual(spec.initials, "asjgf")
        XCTAssertEqual(spec.full, "anythingshejiguifan")

        let bankPDF = converter.convert("银行对账单.pdf")
        XCTAssertEqual(bankPDF.initials, "yhdzdp")
        XCTAssertEqual(bankPDF.full, "yinhangduizhangdanpdf")

        let report = converter.convert("年度财务报表.xlsx")
        XCTAssertTrue(report.initials.hasPrefix("ndcwbb"))
        XCTAssertTrue(report.full.hasPrefix("nianducaiwubaobiao"))
    }

    func testExtensionBSurrogatePairFallback() {
        // Rare Extension B characters may not have ICU Latin transliteration,
        // but must never crash and must keep adjacent CJK/ASCII conversion intact.
        let rare = converter.convert("𠮷")
        XCTAssertTrue(rare.initials.utf8.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") })
        XCTAssertTrue(rare.full.utf8.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") })

        let mixedRare = converter.convert("𠮷祥测试.txt")
        XCTAssertTrue(mixedRare.initials.contains("xcs"))
        XCTAssertTrue(mixedRare.full.contains("xiangceshi"))
    }

    func testConcurrentConversionsAreThreadSafe() async {
        let samples = [
            "银行对账单.pdf",
            "行走路线_v1.txt",
            "重庆重要会议纪要.md",
            "Anything设计规范.md",
            "项目需求文档_v2.md",
            "长城长度测量.csv",
            "音乐快乐时光.mp3",
            "会计报表2026.xlsx"
        ]

        let baseline = samples.map { converter.convert($0) }

        await withTaskGroup(of: (Int, PinyinConversionResult).self) { group in
            for round in 0..<64 {
                let idx = round % samples.count
                let input = samples[idx]
                group.addTask {
                    (idx, PinyinConverter.shared.convert(input))
                }
            }

            for await (idx, actual) in group {
                XCTAssertEqual(actual, baseline[idx])
            }
        }
    }

    func testNFDAndNFCConsistencyForLatinDiacritics() {
        let nfdResume = "re\u{0301}sume\u{0301}_简历.txt"
        let nfcResume = "r\u{00E9}sum\u{00E9}_简历.txt"
        let nfdResult = converter.convert(nfdResume)
        let nfcResult = converter.convert(nfcResume)
        XCTAssertEqual(nfdResult, nfcResult)
        XCTAssertEqual(nfdResult, PinyinConversionResult(initials: "rjlt", full: "resumejianlitxt"))

        let nfdCafe = "cafe\u{0301}shop.txt"
        let nfcCafe = "caf\u{00E9}shop.txt"
        XCTAssertEqual(converter.convert(nfdCafe), converter.convert(nfcCafe))
        XCTAssertEqual(converter.convert(nfdCafe), PinyinConversionResult(initials: "ct", full: "cafeshoptxt"))

        // Combining mark without precomposed NFC scalar must not create false word boundary
        let unprecomposable = "x\u{0301}yz.txt"
        XCTAssertEqual(converter.convert(unprecomposable), PinyinConversionResult(initials: "xt", full: "xyztxt"))
    }
}
