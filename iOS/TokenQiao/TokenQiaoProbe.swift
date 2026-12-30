import CoreGraphics
import CoreText
import Foundation

/// One tap on a drawn keypad, asked for the way a call does. It shows whether
/// the key works, the model sees the picture, and it answers with a step. The
/// real screen isn't sent.
enum TokenQiaoProbe {
    enum Outcome: Equatable {
        case hit(seconds: Double)
        /// Right, once its numbers are read the other way.
        case turned(pixels: Bool, seconds: Double)
        /// It answered with something else. What that was helps to find out why.
        case missed(String)
        case failed(String)
    }
    private static let target = (column: 2, row: 1), columns = 3, rows = 4
    private static let signs = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"]

    static func run(_ access: TokenQiao.Access) async -> Outcome {
        guard let image = keypad(), let photo = ScreenPatch.photo(image) else { return .failed(String(localized: "Couldn’t draw the test picture.")) }
        let messages: [[String: Any]] = [
            ["role": "system", "content": PhoneMove.manual(pixels: access.pixels, folds: false)],
            ["role": "user", "content": "The owner says: Tap the 6."],
            picture(photo, pixels: access.pixels),
        ]
        var steps = TokenQiaoSteps(), text = "", found = [TokenQiaoStep]()
        let start = ContinuousClock.now
        var spent = 0.0
        do {
            for try await piece in try TokenQiaoLine.ask(access, messages: messages, tools: PhoneMove.tools(pixels: access.pixels, chains: access.chains)) {
                text += piece.text ?? ""
                found += steps.add(piece.steps)
                if !found.isEmpty, spent == 0 { spent = (ContinuousClock.now - start) / .seconds(1) }
            }
            found += steps.finish()
        } catch {
            return .failed((error as? TokenQiaoProblem ?? .unreachable).full)
        }
        if spent == 0 { spent = (ContinuousClock.now - start) / .seconds(1) }
        guard let step = found.first else {
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return .missed(words.isEmpty ? String(localized: "It sent an empty answer.") : String(localized: "It answered in words and not with a step: \(String(words.prefix(160)))"))
        }
        let size = (Double(photo.width), Double(photo.height))
        if right(step, size: access.pixels ? size : (1000, 1000)) { return .hit(seconds: spent) }
        if right(step, size: access.pixels ? (1000, 1000) : size) { return .turned(pixels: !access.pixels, seconds: spent) }
        return .missed(String(localized: "It asked for \(step.name) \(String(step.arguments.prefix(160))), which isn’t the 6."))
    }
    static func picture(_ photo: (data: Data, width: Int, height: Int), pixels: Bool, more: String = ":") -> [String: Any] {
        ["role": "user", "content": [
            ["type": "text", "text": "The screen now" + (pixels ? ", \(photo.width) by \(photo.height) pixels" : "") + more],
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + photo.data.base64EncodedString()]],
        ] as [[String: Any]]]
    }
    /// Whether a step lands on the six.
    static func right(_ step: TokenQiaoStep, size: (Double, Double)) -> Bool {
        let point: CGPoint? = switch PhoneMove.read(step.name, step.arguments, size: size) {
        case .tap(let x, let y): CGPoint(x: x, y: y)
        case .taps(let points): points.count == 1 ? points[0] : nil
        default: nil
        }
        return point.map(spot(target.column, target.row).contains) == true
    }

    /// Where a key is, as fractions of the screen from the top left. The six is
    /// off center, so pixels and thousandths land in different places.
    private static func spot(_ column: Int, _ row: Int) -> CGRect {
        CGRect(x: 0.08 + 0.3 * Double(column), y: 0.4 + 0.12 * Double(row), width: 0.24, height: 0.1)
    }
    static func keypad() -> CGImage? {
        let width = 1206.0, height = 2622.0
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let style = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 116, nil),
                     kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
        for (index, sign) in signs.enumerated() {
            let part = spot(index % columns, index / columns)
            // This context counts from the bottom.
            let box = CGRect(x: part.minX * width, y: (1 - part.maxY) * height, width: part.width * width, height: part.height * height)
            context.setFillColor(CGColor(gray: 0.9, alpha: 1))
            context.addPath(CGPath(roundedRect: box, cornerWidth: 56, cornerHeight: 56, transform: nil))
            context.fillPath()
            guard let words = CFAttributedStringCreate(nil, sign as CFString, style) else { continue }
            let line = CTLineCreateWithAttributedString(words)
            context.textPosition = CGPoint(x: box.midX - CTLineGetTypographicBounds(line, nil, nil, nil) / 2, y: box.midY - 40)
            CTLineDraw(line, context)
        }
        return context.makeImage()
    }
}
