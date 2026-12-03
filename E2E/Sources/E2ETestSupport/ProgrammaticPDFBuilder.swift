import CoreGraphics
import CoreText
import Foundation

public enum ProgrammaticPDFBuilder {
    public static func buildPDF(pages: [String]) throws -> Data {
        let output = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)

        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw NSError(
                domain: "ProgrammaticPDFBuilder",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to initialize CGContext PDF consumer"]
            )
        }

        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 14, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font
        ]

        for pageText in pages {
            context.beginPDFPage(nil)
            let attrString = NSAttributedString(string: pageText, attributes: attributes)
            let framesetter = CTFramesetterCreateWithAttributedString(attrString)
            let textRect = CGRect(x: 48, y: 48, width: 516, height: 696)
            let path = CGPath(rect: textRect, transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
        }

        context.closePDF()
        return output as Data
    }
}
