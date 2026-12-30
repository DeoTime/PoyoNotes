import CoreGraphics
import PDFKit

/// A part of a PDF page and where it stands on a page that was given room for answers. The PDF itself stays as it came: a page with slices draws
/// only those parts of it, each at its own size, and what is printed on them is read through the same slices. Both in page points, down from the top.
struct PDFSlice: Sendable, Hashable {
    var source: CGRect
    /// As wide as `source`, and as tall, but for a thin strip drawn out over a gap to carry a border or a tint through it.
    var target: CGRect

    var isStrip: Bool { abs(target.height - source.height) > 0.01 }

    var toPage: CGAffineTransform {
        CGAffineTransform(translationX: target.minX, y: target.minY)
            .scaledBy(x: target.width / source.width, y: target.height / source.height)
            .translatedBy(x: -source.minX, y: -source.minY)
    }

    static func distance(_ point: CGPoint, from rect: CGRect) -> CGFloat {
        hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
    }
}

/// Without slices a page shows the whole of its PDF page, and all of these give back what they are given.
extension [PDFSlice] {
    /// The parts that something is printed on.
    private var printed: [PDFSlice] { filter { !$0.isStrip } }

    /// The slice nearest to a point of the PDF page.
    func nearest(_ point: CGPoint) -> PDFSlice? {
        printed.min { PDFSlice.distance(point, from: $0.source) < PDFSlice.distance(point, from: $1.source) }
    }

    /// Where something printed on the PDF page is on this page. Nil when this page doesn't show it. It goes by its middle, as the boxes of two lines
    /// overlap a little at a cut.
    func onPage(_ rect: CGRect) -> CGRect? {
        guard !isEmpty else { return rect }
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        return printed.first { $0.source.contains(middle) }.map { rect.applying($0.toPage) }
    }

    /// Where a point of this page is on the PDF page, by the slice it is on or nearest to.
    func inSource(_ point: CGPoint) -> CGPoint {
        printed.min { PDFSlice.distance(point, from: $0.target) < PDFSlice.distance(point, from: $1.target) }
            .map { point.applying($0.toPage.inverted()) } ?? point
    }

    /// The part a point of this page is on, and nil in the room between them.
    func holding(_ point: CGPoint) -> PDFSlice? { printed.first { $0.target.contains(point) } }

    /// For what is kept by page: empty without slices, so nothing kept before there were any is made again.
    var key: String {
        isEmpty ? "" : "|cut:" + map { "\($0.source.minX),\($0.source.minY),\($0.source.width),\($0.source.height),\($0.target.minY),\($0.target.height)" }.joined(separator: ";")
    }
}

extension NotebookPage {
    static let slicesKey = "pdfSlices"

    var pdfSlices: [PDFSlice] {
        get {
            guard let raw = extra[Self.slicesKey]?.arrayValue, case .pdf = background, paperID == nil else { return [] }
            let slices = raw.compactMap { value -> PDFSlice? in
                guard let n = value.arrayValue?.compactMap(\.doubleValue), n.count == 6, n.allSatisfy(\.isFinite), n[2] > 0, n[3] > 0, n[5] > 0 else { return nil }
                return PDFSlice(source: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), target: CGRect(x: n[0], y: n[4], width: n[2], height: n[5]))
            }
            return slices.count == raw.count ? slices : []
        }
        set {
            extra[Self.slicesKey] = newValue.isEmpty ? nil : .array(newValue.map { slice in
                let numbers = [slice.source.minX, slice.source.minY, slice.source.width, slice.source.height, slice.target.minY, slice.target.height]
                return .array(numbers.map { .number(Double($0)) })
            })
        }
    }

    /// The pages this one becomes with its PDF page shown as `sheets` of slices. The first stays this page, so that homework, links and bookmarks
    /// still find it. What the PDF brought along, its links, goes where the print under it goes.
    func spread(over sheets: [[PDFSlice]]) -> [NotebookPage] {
        var pages = sheets.indices.map { number -> NotebookPage in
            var page = number == 0 ? self : duplicated()
            if number > 0 {
                page.inkHash = nil
                page.notes = ""
            }
            page.items = []
            page.pdfSlices = sheets[number]
            return page
        }
        let slices = sheets.indices.flatMap { number in sheets[number].filter { !$0.isStrip }.map { (page: number, slice: $0) } }
        for var item in items {
            guard let best = slices.min(by: { PDFSlice.distance(item.center, from: $0.slice.source) < PDFSlice.distance(item.center, from: $1.slice.source) }) else { continue }
            item.center.y += best.slice.target.minY - best.slice.source.minY
            pages[best.page].items.append(item)
        }
        return pages
    }
}

extension [NotebookPage] {
    /// Of the pages one PDF page was spread over, the one that shows where a link or a contents entry goes.
    func showing(_ destination: PDFDestination, on sheet: PDFPage) -> UUID? {
        guard let size = first?.size else { return nil }
        let box = sheet.bounds(for: .cropBox), point = destination.point
        // PDFKit gives a huge number for a side that isn't set.
        let place = CGPoint(x: abs(point.x) < 1e6 ? point.x : box.minX, y: abs(point.y) < 1e6 ? point.y : box.maxY)
            .applying(NotebookFind.transform(of: sheet, to: size))
        let parts = flatMap { page in page.pdfSlices.filter { !$0.isStrip }.map { (id: page.id, source: $0.source) } }
        // Beside it is another column, which may be on another page.
        let under = parts.filter { $0.source.minX <= place.x && place.x < $0.source.maxX }, held = under.isEmpty ? parts : under
        // A destination is often set a line above its heading, so the last points of a slice don't count.
        let below = held.filter { $0.source.maxY > place.y + 14 }
        let found = below.min { ($0.source.minY, abs($0.source.minX - place.x)) < ($1.source.minY, abs($1.source.minX - place.x)) }
        return (found ?? held.max { $0.source.maxY < $1.source.maxY })?.id
    }
}
