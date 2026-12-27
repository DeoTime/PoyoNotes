import Foundation

/// One piece of homework: what it is, the course it is for, the day it is due and the page it is done on.
struct Homework: Sendable, Hashable, Identifiable {
    var id: UUID
    var title: String
    /// A folder: the course, or a unit inside one. Kept when that folder is gone, and shown under no course until it is back.
    var courseID: UUID?
    /// The day it is due, as "2027-01-08", so it stays that day in any time zone.
    var due: String?
    var doneAt: Date?
    var notebookID: UUID?
    var pageID: UUID?
    var createdAt: Date
    /// When anything about it last changed, which settles homework changed on two devices.
    var changedAt: Date?
    /// The mistakes that were found in it. Nil until it has been checked.
    var check: HomeworkCheck?
    var extra: [String: JSONValue] = [:]
    var undecoded: [String: UndecodedField] = [:]

    init(id: UUID = UUID(), title: String, courseID: UUID? = nil, due: String? = nil, notebookID: UUID? = nil, pageID: UUID? = nil,
         createdAt: Date = .now) {
        self.id = id
        self.title = title
        self.courseID = courseID
        self.due = due
        self.notebookID = notebookID
        self.pageID = pageID
        self.createdAt = createdAt
    }

    /// The same homework, whenever it was stamped.
    func isUnchanged(from other: Homework) -> Bool {
        var other = other
        other.changedAt = changedAt
        return self == other
    }
}

/// `Library/homework.json`, one list for the whole library, since homework can come before any notebook for it.
/// Read as tolerantly as `folders.json`.
struct HomeworkFile: Sendable, Hashable {
    var homework: [Homework] = []
    /// What was deleted and when, so an older copy doesn't bring it back.
    var removed: [UUID: Date] = [:]
    var opaque: [JSONValue] = []
    var extra: [String: JSONValue] = [:]

    init(homework: [Homework] = [], removed: [UUID: Date] = [:]) {
        self.homework = homework
        self.removed = removed
    }

    static func read(_ root: StorageRoot) -> HomeworkFile {
        Quarantine.read(root.homeworkFile) { HomeworkFile($0) } ?? HomeworkFile()
    }

    /// Nil for data that isn't a list of homework.
    init?(_ data: Data) {
        guard var object = (try? JSONValue.parse(data))?.objectValue, object["homework"].map({ $0.arrayValue != nil }) ?? true else { return nil }
        let values = object.removeValue(forKey: "homework")?.arrayValue ?? []
        for (key, value) in object.removeValue(forKey: "removed")?.objectValue ?? [:] {
            if let id = UUID(uuidString: key), let date = value.dateValue { removed[id] = date }
        }
        extra = object
        for raw in values {
            guard let object = raw.objectValue, let id = object["id"]?.uuidValue, let title = object["title"]?.stringValue else {
                opaque.append(raw)
                continue
            }
            var reader = ObjectReader(object)
            _ = reader.take("id")
            _ = reader.take("title")
            var item = Homework(id: id, title: title, courseID: reader.optionalUUID("course"), due: reader.optionalString("due"),
                                notebookID: reader.optionalUUID("notebook"), pageID: reader.optionalUUID("page"),
                                createdAt: reader.date("createdAt", default: .now))
            if let due = item.due, ActivityFile.date(forKey: due, calendar: .current) == nil {
                item.due = nil
                reader.keepUndecoded("due", raw: .string(due), fallback: .null)
            }
            item.doneAt = reader.optionalDate("doneAt")
            item.changedAt = reader.optionalDate("changedAt")
            if let raw = object["check"], raw != .null {
                item.check = HomeworkCheck(json: raw)
                if item.check == nil { reader.keepUndecoded("check", raw: raw, fallback: .null) } else { _ = reader.take("check") }
            }
            item.extra = reader.remaining
            item.undecoded = reader.undecoded
            homework.append(item)
        }
    }

    func encoded() throws -> Data {
        let encoded = homework.map { item -> JSONValue in
            var writer = ObjectWriter(base: item.extra, undecoded: item.undecoded)
            writer.set("id", .string(item.id.uuidString))
            writer.set("title", .string(item.title))
            writer.set("course", item.courseID.map { .string($0.uuidString) } ?? .null)
            writer.set("due", item.due.map { .string($0) } ?? .null)
            writer.set("doneAt", item.doneAt.map(ManifestCodec.encodeDate) ?? .null)
            writer.set("notebook", item.notebookID.map { .string($0.uuidString) } ?? .null)
            writer.set("page", item.pageID.map { .string($0.uuidString) } ?? .null)
            writer.set("createdAt", ManifestCodec.encodeDate(item.createdAt))
            writer.set("changedAt", item.changedAt.map(ManifestCodec.encodeDate) ?? .null)
            if let check = item.check?.json { writer.set("check", check) }
            return .object(writer.values)
        }
        var object = extra
        if object["version"] == nil { object["version"] = .number(1) }
        object["homework"] = .array(encoded + opaque)
        if !removed.isEmpty {
            object["removed"] = .object(Dictionary(uniqueKeysWithValues: removed.map { ($0.key.uuidString, ManifestCodec.encodeDate($0.value)) }))
        }
        return try JSONValue.object(object).serialized()
    }

    func write(_ root: StorageRoot) throws {
        try root.writeLibraryFile(root.homeworkFile) { try encoded() }
    }

    /// Takes the changes the app made between `before` and `after`, stamping the homework it changed and noting what it
    /// deleted. Homework it didn't touch stays as the file has it, so what something else wrote there meanwhile isn't lost.
    mutating func apply(from before: [Homework], to after: [Homework], at date: Date) {
        let previous = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let inFile = Dictionary(homework.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = Set(after.map(\.id))
        var result: [Homework] = []
        for item in after {
            if let old = previous[item.id], item.isUnchanged(from: old) {
                if let current = inFile[item.id] { result.append(current) }
            } else {
                var changed = item
                changed.changedAt = LibraryState.stamp(after: lastSeen(item.id, in: inFile), at: date)
                removed[item.id] = nil
                result.append(changed)
            }
        }
        for item in before where !kept.contains(item.id) {
            removed[item.id] = LibraryState.stamp(after: lastSeen(item.id, in: inFile), at: date)
        }
        result += homework.filter { previous[$0.id] == nil && !kept.contains($0.id) }
        homework = result
    }

    /// The latest stamp the file has for a piece of homework, whether it was changed or deleted then.
    private func lastSeen(_ id: UUID, in items: [UUID: Homework]) -> Date? {
        [items[id]?.changedAt, removed[id]].compactMap { $0 }.max()
    }

    /// Adds what `other` has and this list hasn't, and returns how much that was. It counts as a change made now, so a
    /// delete made earlier doesn't take it away again.
    mutating func addMissing(from other: HomeworkFile, at date: Date) -> Int {
        let known = Set(homework.map(\.id))
        let missing = other.homework.filter { !known.contains($0.id) }
        apply(from: homework, to: homework + missing, at: date)
        return missing.count
    }

    /// Both copies' homework, each as it was last changed, less what was deleted since. This copy's order is kept, with
    /// what only the other has after it.
    func merged(with other: HomeworkFile) -> HomeworkFile {
        let removed = removed.merging(other.removed, uniquingKeysWith: max)
        let theirs = Dictionary(other.homework.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ours = Set(homework.map(\.id))
        var homework = homework.map { item in
            guard let their = theirs[item.id], their.stamp > item.stamp else { return item }
            return their
        }
        homework += other.homework.filter { !ours.contains($0.id) }
        homework.removeAll { item in removed[item.id].map { $0 >= item.stamp } ?? false }
        var result = self
        result.homework = homework
        result.removed = removed
        result.opaque += other.opaque.filter { !opaque.contains($0) }
        return result
    }
}

private extension Homework {
    /// When it was last changed, or made.
    var stamp: Date { changedAt ?? createdAt }
}

/// The days homework is told apart by, as day keys, which sort as the days do.
struct HomeworkDays: Equatable {
    let today: String
    let tomorrow: String
    /// The same weekday next week, and the last day that counts as soon.
    let nextWeek: String

    /// Counted on the calendar from `today`, a day key.
    init(today: String) {
        self.today = today
        tomorrow = Self.day(1, after: today)
        nextWeek = Self.day(7, after: today)
    }

    private static func day(_ count: Int, after key: String) -> String {
        let calendar = ActivityFile.gregorian(.current)
        guard let noon = DailyJournal.date(fromKey: key), let day = calendar.date(byAdding: .day, value: count, to: noon) else { return key }
        return ActivityFile.dayKey(for: day, calendar: calendar)
    }
}

/// The parts the list of homework is in, in order.
enum HomeworkGroup: CaseIterable {
    case overdue, today, soon, later, undated, done

    static func of(_ item: Homework, days: HomeworkDays) -> HomeworkGroup {
        if item.doneAt != nil { return .done }
        guard let due = item.due else { return .undated }
        if due < days.today { return .overdue }
        if due == days.today { return .today }
        return due <= days.nextWeek ? .soon : .later
    }
}

extension [Homework] {
    /// What is still to do, soonest first, with what has no day after the rest.
    var toDo: [Homework] {
        filter { $0.doneAt == nil }.sorted { first, second in
            if first.due != second.due {
                guard let day = first.due else { return false }
                return second.due.map { day < $0 } ?? true
            }
            return first.createdAt < second.createdAt
        }
    }

    /// What is done, the latest first.
    var finished: [Homework] {
        filter { $0.doneAt != nil }.sorted { ($0.doneAt ?? .distantPast) > ($1.doneAt ?? .distantPast) }
    }

    /// The homework of a folder and of every folder inside it.
    func inside(_ folder: UUID, of tree: FolderTree) -> [Homework] {
        let folders = tree.subtree(folder)
        return filter { $0.courseID.map(folders.contains) ?? false }
    }
}
