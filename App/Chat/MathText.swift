// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SwiftMath
import AdastrionClient

/// Inline Markdown with LaTeX. Inline formulas are images sitting on the text baseline; display formulas get a
/// centred line that scrolls when too wide. Text without math renders exactly as plain inline Markdown.
/// Off for temporary sessions: their formulas are drawn each time and never kept in the shared cache.
struct CachesMath: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var cachesMath: Bool {
        get { self[CachesMath.self] }
        set { self[CachesMath.self] = newValue }
    }
}

struct MathMarkdown: View {
    let text: String
    @Environment(\.cachesMath) private var caches
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    #if os(macOS)
    @ScaledMetric(relativeTo:.body) private var fontSize: CGFloat = 13
    #else
    @ScaledMetric(relativeTo:.body) private var fontSize: CGFloat = 17
    #endif

    private enum Block {
        case flow([MathSegment])
        case display(String)
    }

    var body: some View {
        let blocks = Self.blocks(MathText.segments(text))
        ForEach(blocks.indices, id:\.self) { index in
            switch blocks[index] {
            case .display(let tex):
                display(tex)
            case .flow(let segments):
                if let line = flow(segments) {
                    line.textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }
            }
        }
    }

    private static func blocks(_ segments: [MathSegment]) -> [Block] {
        var blocks: [Block] = [], flow: [MathSegment] = []
        for segment in segments {
            if case .formula(let tex, true) = segment {
                if !flow.isEmpty { blocks.append(.flow(flow)) }
                blocks.append(.display(tex))
                flow = []
            } else {
                flow.append(segment)
            }
        }
        if !flow.isEmpty { blocks.append(.flow(flow)) }
        return blocks
    }

    /// Styles the Markdown once with a mark in place of each inline formula, then swaps each mark for its image.
    private func flow(_ segments: [MathSegment]) -> Text? {
        var masked = "", formulas: [String] = []
        for segment in segments {
            switch segment {
            case .text(let text): masked += text
            case .formula(let tex, _): masked.append(MathText.mark); formulas.append(tex)
            }
        }
        masked = masked.trimmingCharacters(in:.newlines)
        guard !masked.trimmingCharacters(in:.whitespaces).isEmpty else { return nil }
        let styled = (try? AttributedString(markdown:masked, options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(masked)
        guard !formulas.isEmpty else { return Text(styled) }
        var line = Text(verbatim:""), start = styled.startIndex, next = formulas.makeIterator()
        for index in styled.characters.indices where styled.characters[index] == MathText.mark {
            line = line + Text(AttributedString(styled[start..<index]))
            if let tex = next.next() { line = line + inline(tex) }
            start = styled.characters.index(after:index)
        }
        return line + Text(AttributedString(styled[start..<styled.endIndex]))
    }

    private func inline(_ tex: String) -> Text {
        guard let formula = FormulaImage.render(tex, display:false, size:fontSize, scale:scale, dark:scheme == .dark, cache:caches) else {
            return Text(verbatim:tex).font(.system(.body,design:.monospaced))
        }
        return Text(Image(formula.image, scale:scale, label:Text(verbatim:tex))).baselineOffset(-formula.descent)
    }

    @ViewBuilder private func display(_ tex: String) -> some View {
        let formula = Group {
            if let drawn = FormulaImage.render(tex, display:true, size:fontSize, scale:scale, dark:scheme == .dark, cache:caches) {
                Image(drawn.image, scale:scale, label:Text(verbatim:tex))
            } else {
                Text(verbatim:tex).font(.system(.body,design:.monospaced)).textSelection(.enabled)
            }
        }
        ViewThatFits(in:.horizontal) {
            formula
            ScrollView(.horizontal) { formula }
        }.frame(maxWidth:.infinity).padding(.vertical,4)
    }
}

/// Draws TeX with SwiftMath into a bitmap, cached by formula, mode, size, scale and colour scheme. Only TeX that
/// `MathText.safeTeX` lets through reaches SwiftMath, and only images within `MathText.bitmap`'s size are drawn.
@MainActor private enum FormulaImage {
    private final class Entry {
        let image: CGImage?
        let descent: CGFloat
        init(_ image: CGImage?, _ descent: CGFloat) { self.image = image; self.descent = descent }
    }
    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()
    private static let pad: CGFloat = 1

    /// The image's baseline sits `descent` points above its bottom edge. Nil when SwiftMath cannot read the TeX.
    static func render(_ tex: String, display: Bool, size: CGFloat, scale: CGFloat, dark: Bool, cache keep: Bool = true) -> (image: CGImage, descent: CGFloat)? {
        guard keep else { return draw(tex, display:display, size:size, scale:scale, dark:dark) }
        let key = "\(display) \(size) \(scale) \(dark) \(tex)" as NSString
        if let entry = cache.object(forKey:key) { return entry.image.map { (image:$0, descent:entry.descent) } }
        let drawn = draw(tex, display:display, size:size, scale:scale, dark:dark)
        let bytes = drawn.map { $0.image.bytesPerRow * $0.image.height } ?? 0
        cache.setObject(Entry(drawn?.image, drawn?.descent ?? 0), forKey:key, cost:max(bytes, key.length * 2))
        return drawn
    }

    private static func draw(_ tex: String, display: Bool, size: CGFloat, scale: CGFloat, dark: Bool) -> (image: CGImage, descent: CGFloat)? {
        // Every path, cached or not (temporary chats skip the cache), passes the guard before SwiftMath sees the TeX.
        guard let tex = MathText.safeTeX(tex) else { return nil }
        let label = MTMathUILabel(frame:.zero)
        label.labelMode = display ? .display : .text
        label.textAlignment = .left
        label.fontSize = size
        #if os(macOS)
        label.textColor = NSColor(white:dark ? 1 : 0, alpha:0.85)
        #else
        label.textColor = UIColor.label.resolvedColor(with:UITraitCollection(userInterfaceStyle:dark ? .dark : .light))
        #endif
        label.latex = tex
        guard label.error == nil else { return nil }
        #if os(macOS)
        let natural = label.fittingSize
        #else
        let natural = label.intrinsicContentSize
        #endif
        // SwiftMath centres anything shorter than half the font size; at that height the baseline sits at `descent`.
        label.frame = CGRect(x:0, y:0, width:natural.width, height:max(natural.height, size / 2))
        #if os(macOS)
        label.layout()
        #else
        label.layoutSubviews()
        #endif
        guard let list = label.displayList, list.width > 0 else { return nil }
        // A bitmap context is y-up like SwiftMath's own drawing, so no flip is needed.
        guard let pixels = MathText.bitmap(width:Double(label.frame.width + 2 * pad), height:Double(label.frame.height + 2 * pad),
                                           scale:Double(scale)),
              let context = CGContext(data:nil, width:pixels.width, height:pixels.height, bitsPerComponent:8, bytesPerRow:0,
                                      space:CGColorSpaceCreateDeviceRGB(), bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x:scale, y:scale)
        context.translateBy(x:pad, y:pad)
        // SwiftMath strokes fraction and root bars and sets glyph colours through the current UIKit/AppKit context.
        #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext:context, flipped:false)
        list.draw(context)
        NSGraphicsContext.restoreGraphicsState()
        #else
        UIGraphicsPushContext(context)
        list.draw(context)
        UIGraphicsPopContext()
        #endif
        guard let image = context.makeImage() else { return nil }
        return (image:image, descent:list.descent + pad)
    }
}
