import PencilKit
import UIKit

/// Handwritten maths set as formulas while it is written (the Math Pen): what is read together, what carries on the
/// formula before it, and the box it becomes. Kept off the canvas, so it can be tested without one.
enum InkMath {
    /// How long the pen rests before what was written is read. Longer than for words: people stop to think in the
    /// middle of an equation, and each reading is paid for.
    static let pause: TimeInterval = 1.8
    /// Strokes no further apart than this belong to one piece of maths: a fraction's two halves, both sides of an equals sign.
    static let reach: CGFloat = 40
    /// The most pieces read in one go. What is left is read next.
    static let mostPieces = 8

    /// The strokes as separate pieces of maths, from the top of the page down.
    static func groups(_ strokes: [PKStroke]) -> [[PKStroke]] {
        var groups: [(frame: CGRect, strokes: [(place: Int, stroke: PKStroke)])] = []
        for (place, stroke) in strokes.enumerated() {
            var frame = stroke.renderBounds, members = [(place: place, stroke: stroke)]
            // Taking a group in makes the frame larger, which may bring it within reach of another.
            while let near = groups.firstIndex(where: { $0.frame.insetBy(dx: -reach, dy: -reach).intersects(frame) }) {
                let group = groups.remove(at: near)
                frame = frame.union(group.frame)
                members += group.strokes
            }
            groups.append((frame: frame, strokes: members))
        }
        return groups.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
            .map { $0.strokes.sorted { $0.place < $1.place }.map { $0.stroke } }
    }

    // MARK: Chemistry

    /// How near a stroke has to come to a drawing to be part of it. Less than `reach`, so that maths below a drawing is still maths.
    static let drawingReach: CGFloat = 16

    /// The drawings, each with the new strokes that belong to it, and the new strokes that belong to none. A bond between two
    /// drawings makes them one.
    static func joined(_ new: [PKStroke], to drawings: [(strokes: [PKStroke], reach: CGFloat)]) -> (drawings: [[PKStroke]], rest: [PKStroke]) {
        var open = drawings.filter { !$0.strokes.isEmpty }.map { drawing in
            (frame: drawing.strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }, strokes: drawing.strokes, reach: drawing.reach)
        }
        var rest = new, grew = true
        while grew {
            grew = false
            for index in open.indices {
                let near = open[index].frame.insetBy(dx: -open[index].reach, dy: -open[index].reach)
                let joining = rest.filter { near.intersects($0.renderBounds) }
                guard !joining.isEmpty else { continue }
                rest.removeAll { near.intersects($0.renderBounds) }
                open[index].frame = joining.reduce(open[index].frame) { $0.union($1.renderBounds) }
                open[index].strokes += joining
                grew = true
            }
            merging: for first in open.indices {
                for second in open.indices where second > first {
                    let reach = min(open[first].reach, open[second].reach)
                    guard open[first].frame.insetBy(dx: -reach, dy: -reach).intersects(open[second].frame) else { continue }
                    let other = open.remove(at: second)
                    open[first] = (frame: open[first].frame.union(other.frame), strokes: open[first].strokes + other.strokes, reach: reach)
                    grew = true
                    break merging
                }
            }
        }
        return (open.map { $0.strokes }, rest)
    }

    private static let element = "(?:Cl|Br|Si|H|B|C|N|O|F|P|S|I)", bond = "[-=≡:.⋅]"

    /// Whether lines read as maths are really atoms with their bonds and electrons, as in "H-O-H" or "O=C=O", whatever the reader
    /// made of them.
    static func isStructure(_ lines: [String]) -> Bool {
        let plain = bare(lines), all = plain.joined(separator: " ")
        // A bond that stands upright is a line of its own. On one line alone, |C| is an absolute value.
        let upright = plain.count > 1 ? "|[|:.⋅]+" : ""
        guard isAll(plain, "\(bond)*\(element)(?:\(bond)+\(element))*\(bond)*\(upright)") else { return false }
        let marks = all.filter { "-=≡:.⋅|".contains($0) }, atoms = all.split { " -=≡:.⋅|".contains($0) }
        guard atoms.count > 1, marks.count > 1 else { return false }
        if marks.contains(where: { !"-=".contains($0) }) { return true }
        // Nothing but minus and equals signs. These atoms have one bond, so a second makes it an equation, as in F=H-S.
        guard all.range(of: "(?:F|Cl|Br|I|H)=|=(?:F|Cl|Br|I|H)", options: .regularExpression) == nil else { return false }
        let hasHydrogen = all.contains("H-") || all.contains("-H")
        if !marks.contains("=") { return hasHydrogen || Set(atoms).count < atoms.count }
        // A line with one equals sign may be an equation too, as P=S-C is.
        return hasHydrogen || !plain.contains { line in line.filter { $0 == "=" }.count == 1 }
    }

    /// Whether lines may be the first of a structure: one atom, "CH_3", "H-", or a bond or charge alone. What is written next tells, and it
    /// is read again with that, so maths that begins like this is only set later.
    static func mayBeginStructure(_ lines: [String]) -> Bool {
        if isStructure(lines) { return true }
        let plain = bare(lines), all = plain.joined(separator: " ")
        // No atom comes with a 1 below it, but F_1 is a common name in maths.
        let group = "(?:\(element)(?:_?(?:[2-9]|1[0-9]))?)+"
        guard isAll(plain, "\(bond)*\(group)(?:\(bond)+\(group))*\(bond)*|[-=≡:.⋅|+]+") else { return false }
        guard all.contains("=") else { return true }
        // An equals sign is more likely an equation, unless nothing is written round it or it says that something equals itself.
        let sides = all.split(separator: "=", omittingEmptySubsequences: false)
        return sides.allSatisfy(\.isEmpty) || sides.count == 2 && sides[0] == sides[1]
    }

    /// The lines without what LaTeX needs round them, with one character for each kind of bond.
    private static func bare(_ lines: [String]) -> [String] {
        let signs = [("\\cdots", "⋅⋅⋅"), ("\\cdot", "⋅"), ("\\ddot", "⋅⋅"), ("\\equiv", "≡"), ("\\colon", ":"), ("\\vert", "|"), ("\\mid", "|"), ("−", "-"), ("–", "-")]
        return lines.map { line in
            signs.reduce(line) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
                .replacingOccurrences(of: "\\\\(?:mathrm|text)|[{}\\s]", with: "", options: .regularExpression)
        }.filter { !$0.isEmpty }
    }

    private static func isAll(_ lines: [String], _ pattern: String) -> Bool {
        !lines.isEmpty && lines.allSatisfy { $0.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil }
    }

    /// Whether ink at `new` carries on the formula `shown`: further along its last line, or close against it, as a
    /// power or a late denominator is. A line below starts a formula of its own.
    static func continues(_ new: CGRect, after shown: CGRect, lineHeight: CGFloat) -> Bool {
        guard !new.isNull, !shown.isNull, lineHeight > 0 else { return false }
        if InkTyping.join(new, after: shown, lineHeight: lineHeight) == .sameLine, new.minX - shown.maxX <= lineHeight * 3 { return true }
        // Below 0 where they overlap.
        let across = max(new.minX - shown.maxX, shown.minX - new.maxX), down = max(new.minY - shown.maxY, shown.minY - new.maxY)
        return across <= lineHeight * 0.5 && down <= 0 || across <= 0 && down <= lineHeight * 0.25
    }

    /// A text box with one formula to a line, as large as the ink it takes the place of and where that was. nil when
    /// any line is something the page can't set, which is then better left as ink. A box `like` another looks as that does,
    /// and is as large.
    static func box(for lines: [String], replacing ink: CGRect, tint: TextBox.Tint = .ink, like other: TextBox? = nil, pageSize: CGSize) -> PageItem? {
        let lines = lines.map(SolveAnswer.clean).filter { !$0.isEmpty }
        guard !lines.isEmpty, !ink.isNull else { return nil }
        // Set at 20 points first, to see what size makes it as tall as the ink.
        let type = UIFont.systemFont(ofSize: 20), size = MathFormula.size(beside: type), gap: CGFloat = 8
        var height = gap * CGFloat(lines.count - 1)
        for line in lines {
            guard let formula = MathFormula(line, size: size, display: true, textFont: type) else { return nil }
            height += formula.ascent + formula.descent
        }
        var box = other ?? TextBox(string: "", fontSize: min(max((20 * ink.height / max(height, 1)).rounded(), 13), 34), tint: tint)
        box.string = TextBox.formulas(lines)
        let edge: CGFloat = 12, room = max(pageSize.width - edge * 2, 60)
        let width = min(max(box.naturalWidth(limit: room), PageItem.minimumWidth), room)
        let set = CGSize(width: width, height: box.height(width: width))
        let x = min(max(ink.minX, edge), max(pageSize.width - edge - width, edge))
        let y = min(max(ink.midY - set.height / 2, edge), max(pageSize.height - edge - set.height, edge))
        return PageItem(content: .text(box), center: CGPoint(x: x + width / 2, y: y + set.height / 2), size: set)
    }

    /// Where a formula box's formulas stand in it: the box may be wider than they are.
    static func frame(of item: PageItem) -> CGRect {
        let left = item.center.x - item.size.width / 2, top = item.center.y - item.size.height / 2
        let width = item.text?.naturalWidth(limit: item.size.width) ?? item.size.width
        return CGRect(x: left, y: top, width: width, height: item.size.height)
    }

    /// The ink a formula was read from laid over the formula, so that what is written beside it can be read with it.
    static func fitted(_ ink: PKDrawing, to frame: CGRect) -> PKDrawing {
        let bounds = ink.bounds
        guard bounds.width > 1, bounds.height > 1, frame.width > 1, frame.height > 1 else { return ink }
        let scale = CGAffineTransform(scaleX: frame.width / bounds.width, y: frame.height / bounds.height)
        return ink.transformed(using: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY).concatenating(scale)
            .concatenating(CGAffineTransform(translationX: frame.minX, y: frame.minY)))
    }
}

/// What some ink on a page says as maths, for search: ink stays ink when a formula can't be set, or was only solved.
struct InkFormula: Equatable, Sendable {
    var latex: String
    /// When each of its strokes was begun, in milliseconds since 1970. PencilKit gives a stroke no other name that lasts.
    var strokes: [Double]
    /// Everything else a later build wrote about it.
    var raw: [String: JSONValue] = [:]

    init(latex: String, strokes: [PKStroke]) {
        self.latex = latex
        self.strokes = Set(strokes.map(Self.stamp)).sorted()
    }

    init?(json: JSONValue) {
        guard let object = json.objectValue, let latex = object["latex"]?.stringValue,
              let strokes = object["strokes"]?.arrayValue?.compactMap(\.doubleValue), !strokes.isEmpty else { return nil }
        self.latex = latex
        self.strokes = strokes
        raw = object
    }

    var json: JSONValue {
        var object = raw
        object["latex"] = .string(latex)
        object["strokes"] = .array(strokes.map(JSONValue.number))
        return .object(object)
    }

    static func stamp(_ stroke: PKStroke) -> Double { (stroke.path.creationDate.timeIntervalSince1970 * 1000).rounded() }

    /// Whether two stamps are of one stroke. A saved date may come back a hair off.
    static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 1 }

    /// Where it is on the page, or nil once any of its strokes is gone.
    func frame(in ink: PKDrawing) -> CGRect? {
        var frame = CGRect.null, found = Set<Int>()
        for stroke in ink.strokes {
            let stamp = Self.stamp(stroke)
            guard let index = strokes.firstIndex(where: { Self.same($0, stamp) }) else { continue }
            found.insert(index)
            frame = frame.union(stroke.renderBounds)
        }
        // Two strokes begun within a millisecond of each other count as one here.
        return strokes.indices.allSatisfy { index in found.contains { Self.same(strokes[$0], strokes[index]) } } ? frame : nil
    }
}

extension NotebookPage {
    /// Entries this version can't read stay in the manifest untouched, before the rest.
    var inkMath: [InkFormula] {
        get { extra["math"]?.arrayValue?.compactMap(InkFormula.init(json:)) ?? [] }
        set {
            let unreadable = extra["math"]?.arrayValue?.filter { InkFormula(json: $0) == nil } ?? []
            let all = unreadable + newValue.map(\.json)
            extra["math"] = all.isEmpty ? nil : .array(all)
        }
    }

    /// The maths still on the page, with where it is.
    func livingMath(in ink: PKDrawing) -> [(text: String, frame: CGRect)] {
        inkMath.compactMap { formula in formula.frame(in: ink).map { (text: MathRun.key(formula.latex) ?? formula.latex, frame: $0) } }
    }
}

extension NotebookDocument {
    /// Keeps what ink that stays on the page says as maths, in place of what was known about any of it before.
    func noteMath(_ lines: [String], strokes: [PKStroke], onPage pageID: UUID) {
        let lines = lines.map(SolveAnswer.clean).filter { !$0.isEmpty }, stamps = strokes.map(InkFormula.stamp)
        guard !lines.isEmpty, !stamps.isEmpty, let page = pages.first(where: { $0.id == pageID }) else { return }
        let others = page.inkMath.filter { known in !known.strokes.contains { a in stamps.contains { InkFormula.same(a, $0) } } }
        setInkMath(others + lines.map { InkFormula(latex: $0, strokes: strokes) }, onPage: pageID)
    }
}
