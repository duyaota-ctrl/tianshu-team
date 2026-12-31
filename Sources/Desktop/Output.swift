import AppKit
import TianshuCore

// Read-only Kubernetes YAML. Offsets are UTF-16 to match AppKit; no object deserialization.
struct YAMLIndex {
    struct Row {
        let start: Int
        var end: Int = 0                 // first line outside this block
        var literal = false
    }
    let rows: [Row]

    static func matches(_ text: String) -> Bool {
        let sample = String(decoding: text.utf8.prefix(2048), as: UTF8.self)
        let lines = sample.split(whereSeparator: \.isNewline)
        guard lines.count > 1, let first = lines.first else { return false }
        if first.hasPrefix("$ "), first.range(of: #"(?:^|\s)(?:-o\s*=?\s*|--output[= ]+)ya?ml(?:\s|$)"#, options: .regularExpression) != nil { return true }
        return lines.prefix(12).contains { $0.hasPrefix("apiVersion: ") } &&
               lines.prefix(12).contains { $0.hasPrefix("kind: ") }
    }

    // A sequence may be flush with the mapping key above it (typical kubectl output).
    static func build(_ text: String, cancelled: () -> Bool) -> YAMLIndex? {
        var rows: [Row] = []
        var stack: [(row: Int, level: Int)] = []
        var literalLevel: Int?
        var bytes = text
        let complete = bytes.withUTF8 { buf -> Bool in
            var start = 0, offset = 0, contentEnd = 0
            while start < buf.count {
                if rows.count % 4096 == 0 && cancelled() { return false }
                let origin = buf.baseAddress!.advanced(by: start)
                let stop = memchr(origin, 10, buf.count - start).map {
                    start + origin.distance(to: $0.assumingMemoryBound(to: UInt8.self))
                } ?? buf.count
                var p = start
                while p < stop && buf[p] == 32 { p += 1 }
                let line = rows.count
                rows.append(Row(start: offset))
                let skip = p == stop || buf[p] == 13 || (line == 0 && buf[p] == 36)
                let list = !skip && buf[p] == 45 && (p+1 == stop || buf[p+1] == 32)
                let level = (p - start) * 2 + (list ? 1 : 0)
                if let base = literalLevel, skip || level > base {
                    rows[line].literal = true
                    if !skip { contentEnd = line+1 }
                } else if !skip {
                    literalLevel = nil
                    if buf[p] != 35 {
                        while let last = stack.last, last.level >= level {
                            // Exclude trailing comments and blank lines from a folded block.
                            rows[last.row].end = contentEnd
                            stack.removeLast()
                        }
                        // Only an indented successor turns a row into a collapsible header.
                        contentEnd = line+1
                        stack.append((line, level))
                        if let pipe = memchr(origin, 124, stop-start) ?? memchr(origin, 62, stop-start) {
                            let i = start + origin.distance(to: pipe.assumingMemoryBound(to: UInt8.self))
                            if i > p && buf[i-1] == 32 {
                                var j = i-1
                                while j > p && buf[j] == 32 { j -= 1 }
                                if buf[j] == 58 || buf[j] == 45 { literalLevel = level }
                            }
                        }
                    }
                }
                let next = min(stop+1, buf.count)
                offset += next-start
                // Count supplementary scalars as two units. Fast path for ASCII.
                for i in start..<stop where buf[i] >= 128 {
                    if buf[i] < 192 { offset -= 1 }
                    else if buf[i] >= 240 { offset += 1 }
                }
                start = next
            }
            for item in stack { rows[item.row].end = contentEnd }
            return true
        }
        return complete ? YAMLIndex(rows: rows) : nil
    }

    func line(at offset: Int) -> Int {
        var lo = 0, hi = rows.count
        while lo < hi {
            let mid = (lo+hi)/2
            if rows[mid].start <= offset { lo = mid + 1 } else { hi = mid }
        }
        return max(0,lo-1)
    }

    func roots() -> Set<Int> {
        var folded = Set<Int>(), i = 0
        while i < rows.count {
            if rows[i].end > i+1 { folded.insert(i); i = rows[i].end }
            else { i += 1 }
        }
        return folded
    }

    struct Projection {
        var text: String
        var gaps: [(visible: Int, delta: Int)] = []
        func sourceOffset(_ position: Int) -> Int {
            var lo = 0, hi = gaps.count
            while lo < hi {
                let mid = (lo+hi)/2
                if gaps[mid].visible <= position { lo = mid + 1 } else { hi = mid }
            }
            return position + (lo == 0 ? 0 : gaps[lo-1].delta)
        }
    }

    func project(_ text: String, folding folded: Set<Int>) -> Projection {
        if folded.isEmpty { return Projection(text: text) }
        let original = text as NSString
        var result = Projection(text: ""), cursor = 0, delta = 0
        for i in folded.sorted() where rows.indices.contains(i) {
            let row = rows[i]
            guard row.start >= cursor, row.end > i+1 else { continue }
            let start = rows[i+1].start
            let end = row.end < rows.count ? rows[row.end].start : original.length
            var cut = start - 1
            if cut > cursor && original.character(at: cut-1) == 13 { cut -= 1 }
            let mark = "    ⋯  \(row.end-i-1) 行\n"
            result.text += original.substring(with: NSRange(location: cursor, length: cut-cursor)) + mark
            delta += end-cut-mark.utf16.count
            result.gaps.append((end-delta, delta))
            cursor = end
        }
        result.text += original.substring(from: cursor)
        return result
    }
}

// Color only paragraphs TextKit requests, including wrapped logical lines.
enum YAMLTint {
    static let key = rgb(0x81C9FF), string = rgb(0xA3DCC1), number = rgb(0xF7BA86)
    static let keyword = rgb(0xCEA6FF), comment = rgb(0x8795AC), dash = rgb(0x67DBD6)
    static let token = try! NSRegularExpression(pattern: ##""(?:\\.|[^"\\])*"|'(?:''|[^'])*'|(?:^|(?<=\s))#.*|[^\s,\[\]{}]+|[\[\]{},]"##)
    static let scalar = try! NSRegularExpression(pattern: #"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$"#)
    static func spans(_ line: String, literal: Bool, apply: (NSRange, NSColor) -> Void) {
        let ns = line as NSString
        guard ns.length > 0, !line.hasPrefix("$ ") else { return }
        if literal || ns.length > 8192 { apply(NSRange(location: 0,length: ns.length),string); return }
        var value = false
        let range = NSRange(location: 0, length: ns.length)
        for m in token.matches(in: line, range: range) {
            let word = ns.substring(with: m.range)
            let end = NSMaxRange(m.range)
            let color: NSColor
            if word == "⋯" { apply(NSRange(location: m.range.location,length: ns.length-m.range.location), comment); break }
            if word.hasPrefix("#") { color = comment }
            else if word == "-" || word == "---" || word == "..." { color = dash }
            else if word == ":" || word.hasSuffix(":") || (end < ns.length && ns.character(at: end) == 58) {
                color = key; value = true
            } else if ["true","false","null","~","|",">","|-",">-"].contains(word.lowercased()) || word.hasPrefix("&") || word.hasPrefix("*") {
                color = keyword
            } else if scalar.firstMatch(in: word, range: NSRange(location: 0, length: m.range.length)) != nil {
                color = number
            } else if word.hasPrefix("'") || word.hasPrefix("\"") || value { color = string }
            else { continue }
            apply(m.range, color)
        }
    }
}

// TextKit 2 supplies glyph layers separately from NSView.draw. Keep the gutter
// in a fixed sibling of the scroll view and track the clip view's actual bounds.
final class YAMLStrip: NSView {
    weak var owner: CommandOutputView?
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { owner?.drawNumbers() }
    override func mouseDown(with event: NSEvent) {
        owner?.foldAt(convert(event.locationInWindow, from: nil))
    }
}

final class CommandOutputView: NSTextView {
    private let strip = YAMLStrip()
    func installStrip(in scroll: NSScrollView) {
        strip.owner = self
        strip.isHidden = true
        strip.toolTip = "点击箭头折叠或展开区块"
        scroll.superview?.addSubview(strip)
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(self,selector: #selector(refreshStrip),name: name,object: scroll.contentView)
        }
    }
    func redrawStrip() { strip.needsDisplay = true }
    @objc private func refreshStrip() {
        strip.isHidden = yaml == nil
        guard !strip.isHidden, let clip = enclosingScrollView?.contentView, let parent = strip.superview else { return }
        let visible = clip.convert(clip.bounds, to: parent)
        strip.frame = NSRect(x: visible.minX, y: visible.minY, width: 65, height: visible.height)
        strip.needsDisplay = true
    }

    func foldAt(_ point: NSPoint) {
        if let (_, row) = gutter.first(where: { $0.0.contains(point) }) { toggleFold(row) }
    }

    override var textContainerOrigin: NSPoint {
        var point = super.textContainerOrigin
        if isYAML { point.x += 25 }
        return point
    }
    private var yamlID = UUID()
    private let indexer: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private(set) var yaml: YAMLIndex?
    private(set) var foldedLines: Set<Int> = []
    private var source = ""
    private var page = YAMLIndex.Projection(text: "")
    var onYAML: ((Bool) -> Void)?
    var onFold: ((Set<Int>) -> Void)?
    private(set) var gutter: [(NSRect, Int)] = []
    var isYAML: Bool { !source.isEmpty }
    var unabridgedText: String { isYAML ? source : string }

    func prepareYAML(_ text: String, restore: Set<Int> = []) {
        yamlID = UUID()
        indexer.cancelAllOperations()
        yaml = nil
        page = .init(text: "")
        foldedLines = []
        gutter = []
        source = YAMLIndex.matches(text) ? text : ""
        textContainerInset = NSSize(width: isYAML ? 40 : 15, height: 14)
        refreshStrip()
        onYAML?(isYAML)
        guard isYAML else { return }
        let id = yamlID
        let work = BlockOperation()
        work.addExecutionBlock { [weak work, weak self] in
            guard let index = YAMLIndex.build(text, cancelled: { work?.isCancelled != false }) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.yamlID == id else { return }
                self.yaml = index
                self.refreshStrip()
                if let lm = self.textLayoutManager, let visible = lm.textViewportLayoutController.viewportRange {
                    lm.invalidateRenderingAttributes(for: visible)
                }
                self.onYAML?(true)
                if !restore.isEmpty { self.setFolds(restore) }
                else { self.needsDisplay = true }
            }
        }
        indexer.addOperation(work)
    }

    func setFolds(_ lines: Set<Int>) {
        guard let yaml else { return }
        let position = readingPosition
        foldedLines = lines
        page = yaml.project(source, folding: lines)
        onFold?(lines)
        gutter = []
        render(page.text, placeholder: false, at: OutputPosition(origin: position.origin))
        refreshStrip()
        needsDisplay = true
    }

    func fieldName(_ line: Int) -> String {
        guard let yaml, line+1 < yaml.rows.count else { return "" }
        let start = yaml.rows[line].start
        let length = min(45, yaml.rows[line+1].start - start)
        let name = (source as NSString).substring(with: NSRange(location: start, length: length))
        return name.split(separator: ":").first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "第 \(line+1) 行"
    }

    func toggleFold(_ line: Int) {
        guard let yaml, yaml.rows.indices.contains(line), yaml.rows[line].end > line+1 else { return }
        var next = foldedLines
        if !next.insert(line).inserted { next.remove(line) }
        setFolds(next)
    }

    func setupColors() {
        textLayoutManager?.renderingAttributesValidator = { [weak self] manager, fragment in
            guard let self, self.isYAML, let content = manager.textContentManager,
                  let paragraph = fragment.textElement as? NSTextParagraph else { return }
            let start = fragment.rangeInElement.location
            var literal = false
            if let index = self.yaml, !index.rows.isEmpty {
                let offset = content.offset(from: content.documentRange.location, to: start)
                let row = index.line(at: self.page.sourceOffset(offset))
                literal = index.rows[row].literal
            }
            YAMLTint.spans(paragraph.attributedString.string, literal: literal) { range, color in
                if let from = content.location(start, offsetBy: range.location),
                   let to = content.location(from, offsetBy: range.length), let r = NSTextRange(location: from, end: to) {
                    manager.setRenderingAttributes([.foregroundColor: color], for: r)
                }
            }
        }
    }

    func drawNumbers() {
        guard let yaml, !yaml.rows.isEmpty, let manager = textLayoutManager,
              let content = manager.textContentManager,
              let visible = manager.textViewportLayoutController.viewportRange else { return }
        gutter = []
        let inset = textContainerOrigin, bounds = visibleRect
        let height = (font?.pointSize ?? 13) + 3
        let attrs: [NSAttributedString.Key:Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: rgb(0x8291A8)]
        rgb(0x293442).setFill()
        NSRect(x: inset.x-2, y: 0, width: 1, height: bounds.height).fill()
        manager.enumerateTextLayoutFragments(from: visible.location,options: []) { fragment in
            let y = fragment.layoutFragmentFrame.minY + inset.y - bounds.minY
            if y > bounds.height { return false }
            if y + height < 0 { return true }
            let offset = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            guard offset < self.textStorage!.length else { return false }
            let row = yaml.line(at: self.page.sourceOffset(offset))
            let number = String(row+1) as NSString
            let size = number.size(withAttributes: attrs)
            number.draw(at: NSPoint(x: inset.x-22-size.width, y: y+(height-size.height)/2),withAttributes: attrs)
            if yaml.rows[row].end > row+1 {
                let folded = self.foldedLines.contains(row)
                let x = inset.x-12, mid = y + height/2
                let path = NSBezierPath()
                path.lineWidth = 1.5
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.move(to: NSPoint(x: x-(folded ? 2 : 3), y: mid-(folded ? 3 : 1.5)))
                path.line(to: NSPoint(x: x+(folded ? 1 : 0), y: mid+(folded ? 0 : 1.5)))
                path.line(to: NSPoint(x: x+(folded ? -2 : 3), y: mid+(folded ? 3 : -1.5)))
                (folded ? rgb(0x5ADBC2) : rgb(0x93ABC1)).setStroke()
                path.stroke()
                self.gutter.append((NSRect(x: 0, y: y, width: inset.x, height: height), row))
            }
            return true
        }
    }

    var didCopy: (() -> Void)?

    override func copy(_ sender: Any?) {
        let board = NSPasteboard.general
        let before = board.changeCount
        super.copy(sender)
        if board.changeCount != before { didCopy?() }
    }

    private static let separators = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.")).inverted

    override func selectionRange(forProposedRange proposed: NSRange, granularity: NSSelectionGranularity) -> NSRange {
        let base = super.selectionRange(forProposedRange: proposed, granularity: granularity)
        guard granularity == .selectByWord, base.location != NSNotFound else { return base }
        guard let text = textStorage?.mutableString else { return base }
        guard NSMaxRange(base) <= text.length, base.length > 0,
              text.substring(with: base).rangeOfCharacter(from: Self.separators) == nil else { return base }
        let left = text.rangeOfCharacter(from: Self.separators, options: .backwards, range: NSRange(location: 0, length: base.location))
        let end = NSMaxRange(base)
        let right = text.rangeOfCharacter(from: Self.separators, options: [], range: NSRange(location: end, length: text.length-end))
        let start = left.location == NSNotFound ? 0 : NSMaxRange(left)
        return NSRange(location: start, length: (right.location == NSNotFound ? text.length : right.location)-start)
    }

    override func mouseDown(with event: NSEvent) {
        // AppKit does the hit testing. Asking for layoutManager here permanently
        // switches a TextKit 2 document to the eager compatibility layout engine.
        super.mouseDown(with: event)
        guard event.clickCount == 2, selectedRange().length > 0, let text = textStorage?.mutableString else { return }
        let range = selectionRange(forProposedRange: selectedRange(), granularity: .selectByWord)
        guard range.length > 0, NSMaxRange(range) <= text.length else { return }
        let word = text.substring(with: range)
        guard !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        setSelectedRange(range)
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(word, forType: .string) { didCopy?() }
    }

    var readingPosition: OutputPosition {
        OutputPosition(origin: visibleRect.origin, selection: selectedRange())
    }

    func show(_ text: String, placeholder: Bool = false, at position: OutputPosition = OutputPosition(), folds: Set<Int> = [], streaming: Bool = false) {
        prepareYAML(placeholder || streaming ? "" : text, restore: folds)
        render(text, placeholder: placeholder, at: position)
    }

    private func render(_ text: String, placeholder: Bool, at position: OutputPosition) {
        guard let storage = textStorage else { return }
        let content = NSMutableAttributedString(string: text, attributes: [
            .font: font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: placeholder ? rgb(0xA5AABE) : rgb(0xE1E3EB)
        ])
        if text.hasPrefix("$ ") {
            let first = content.mutableString.lineRange(for: NSRange(location: 0, length: 0))
            content.addAttribute(.foregroundColor, value: rgb(0x85D3FF), range: first)
        }
        storage.setAttributedString(content)
        setSelectedRange(NSMaxRange(position.selection) <= storage.length ? position.selection : NSRange(location: 0, length: 0))
        if position.origin.y > 0 {
            // Materialize the viewport before scrolling, or the clip view clamps to zero.
            layoutSubtreeIfNeeded()
            scrollRangeToVisible(selectedRange())
        }
        scroll(position.origin)
    }

    func appendOutput(_ chunk: String) {
        guard !chunk.isEmpty, let storage = textStorage else { return }
        let position = readingPosition
        storage.append(NSAttributedString(string: chunk, attributes: [
            .font: font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: rgb(0xE1E3EB)
        ]))
        if selectedRange() != position.selection { setSelectedRange(position.selection) }
        if visibleRect.origin != position.origin { scroll(position.origin) }
    }
}
