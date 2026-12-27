import Foundation

/// The folders as courses: a course is a folder at the top, and the folders inside it are its units.
struct ServerCourses {
    private let folders: [FolderEntry]
    private let known: Set<UUID>
    private let tree: FolderTree

    init(_ root: StorageRoot) {
        folders = FolderFile.read(root).folders
        known = Set(folders.map(\.id))
        tree = FolderTree(folders.map { FolderTree.Node(id: $0.id, parent: $0.parentID, name: $0.name, sortIndex: $0.sortIndex) })
    }

    /// Nil for a folder that has gone.
    func course(of folder: UUID?) -> UUID? {
        guard let folder, known.contains(folder) else { return nil }
        return tree.course(of: folder)
    }

    var json: JSONValue {
        .array(folders.map { folder -> JSONValue in
            let hex = (ClothColor(rawValue: folder.clothRaw) ?? .slate).hex
            return .object(["id": .id(folder.id), "name": .string(folder.name), "color": .string(String(format: "#%06X", hex)),
                            "parentID": tree.parent(of: folder.id).map(JSONValue.id) ?? .null, "order": .number(Double(folder.sortIndex))])
        })
    }
}

/// What the server is told of the library itself: its courses, homework and wrong questions for a computer to show, and
/// the library's own files to bring them back from. Whatever is about a locked notebook is taken out of all of it.
struct ServerLibrary {
    private(set) var json = JSONValue.null
    /// The files it names.
    private(set) var files: [ServerBlob: URL] = [:]
    /// Their hashes, for the next time.
    private(set) var known: [String: ServerState.File] = [:]
    /// The notebooks it says something about, none of which may be locked by the time it is sent.
    private(set) var sources: Set<UUID> = []
    private let before: [String: ServerState.File]

    /// `filed` are the notebooks that may be sent and `hidden` those that may not. Files written anew without those go into `workspace`.
    init(root: StorageRoot, filed: [UUID: LibraryState], hidden: Set<UUID>, known before: [String: ServerState.File], workspace: URL) throws {
        self.before = before
        let courses = ServerCourses(root)
        let list = Self.homework(in: root, hidden: hidden)
        let homework = list?["homework"]?.arrayValue ?? []
        let mistakes = try self.mistakes(root, filed, courses)
        let listed = try self.listed(root, hidden: hidden, homework: list, workspace: workspace)
        var items: [JSONValue] = []
        for entry in homework {
            // The notebook its mistakes are from may be another than the one it is in now.
            if let checked = entry["check"]?["notebook"]?.uuidValue, filed[checked] != nil { sources.insert(checked) }
            if let item = item(for: entry, filed, courses) { items.append(item) }
        }
        json = .object(["courses": courses.json, "homework": .array(items),
                        "mistakes": .array(mistakes), "files": .object(listed)])
    }

    private mutating func add(_ url: URL, as name: String) throws -> ServerBlob {
        let file = try ServerState.File(url, known: before[name])
        known[name] = file
        files[file.blob] = url
        return file.blob
    }

    // MARK: Homework

    /// `homework.json` without what is about a hidden notebook. Read as plain JSON, so a list from a newer version goes whole.
    private static func homework(in root: StorageRoot, hidden: Set<UUID>) -> JSONValue? {
        guard let data = try? Data(contentsOf: root.library.appending(path: "homework.json")), var object = (try? JSONValue.parse(data))?.objectValue else { return nil }
        let list = object["homework"]?.arrayValue ?? []
        object["homework"] = .array(list.filter { entry in entry["notebook"]?.uuidValue.map { !hidden.contains($0) } ?? true }.map { entry in
            // Its mistakes may be from a notebook that it was in before.
            guard let checked = entry["check"]?["notebook"]?.uuidValue, hidden.contains(checked), var rest = entry.objectValue else { return entry }
            rest["check"] = nil
            return .object(rest)
        })
        return .object(object)
    }

    private mutating func item(for entry: JSONValue, _ filed: [UUID: LibraryState], _ courses: ServerCourses) -> JSONValue? {
        guard let id = entry["id"]?.uuidValue else { return nil }
        // A notebook that has gone leaves the homework without its page.
        let notebook = entry["notebook"]?.uuidValue.flatMap { filed[$0] == nil ? nil : $0 }
        if let notebook { sources.insert(notebook) }
        var object: [String: JSONValue] = ["id": .id(id), "title": .string(entry["title"]?.stringValue ?? "")]
        object["courseID"] = courses.course(of: entry["course"]?.uuidValue).map(JSONValue.id) ?? .null
        object["due"] = .day(entry["due"]?.stringValue)
        object["doneAt"] = .date(entry["doneAt"]?.dateValue)
        object["notebookID"] = notebook.map(JSONValue.id) ?? .null
        object["pageID"] = notebook.flatMap { _ in entry["page"]?.uuidValue }.map(JSONValue.id) ?? .null
        return .object(object)
    }

    // MARK: Wrong questions

    /// The flashcards made from a question that went wrong, which have a "wrong" object beside what every card has.
    private mutating func mistakes(_ root: StorageRoot, _ filed: [UUID: LibraryState], _ courses: ServerCourses) throws -> [JSONValue] {
        var result: [JSONValue] = []
        for (id, filing) in filed.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where filing.deletedAt == nil {
            let package = root.package(id)
            guard let data = try? Data(contentsOf: CardFiles.file(in: package)), let cards = (try? JSONValue.parse(data))?["cards"]?.arrayValue else { continue }
            for card in cards {
                guard let wrong = card["wrong"], wrong.objectValue != nil, let cardID = card["id"]?.uuidValue else { continue }
                sources.insert(id)
                var object: [String: JSONValue] = ["id": .id(cardID), "notebookID": .id(id)]
                object["courseID"] = (courses.course(of: wrong["course"]?.uuidValue) ?? courses.course(of: filing.folderID)).map(JSONValue.id) ?? .null
                object["pageID"] = card["pageID"]?.uuidValue.map(JSONValue.id) ?? .null
                object["latex"] = .string(wrong["latex"]?.stringValue ?? "")
                object["answer"] = .string(card["back"]?["text"]?.stringValue ?? "")
                object["reason"] = wrong["reason"]?.stringValue.map(JSONValue.string) ?? .null
                object["createdAt"] = .date(card["createdAt"]?.dateValue)
                object["due"] = .day(card["due"]?.stringValue)
                object["image"] = .null
                // A name with a folder in it could reach into another notebook.
                if let name = card["front"]?["image"]?.stringValue, !name.contains("/") {
                    let url = CardFiles.imageURL(name, in: package)
                    if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                        object["image"] = try add(url, as: "\(id.uuidString)/\(name)").picture(named: name)
                    }
                }
                result.append(.object(object))
            }
        }
        return result
    }

    // MARK: Files

    /// The library's own files by the path each has in a backup, less the `Library/`.
    private mutating func listed(_ root: StorageRoot, hidden: Set<UUID>, homework: JSONValue?, workspace: URL) throws -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for file in [root.foldersFile, root.smartShelvesFile] where FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            result[file.lastPathComponent] = try add(file, as: file.lastPathComponent).json
        }
        if let data = Self.activity(in: root, hidden: hidden) {
            result["activity.json"] = try write(data, as: "activity.json", in: workspace).json
        }
        if let homework {
            result["homework.json"] = try write(homework.serialized(), as: "homework.json", in: workspace).json
        }
        for folder in [root.stickers, root.papers] {
            for (path, url) in LibrarySync.files(in: folder) {
                let name = "\(folder.lastPathComponent)/\(path)"
                result[name] = try add(url, as: name).json
            }
        }
        return result
    }

    private mutating func write(_ data: Data, as name: String, in workspace: URL) throws -> ServerBlob {
        let url = workspace.appending(path: name), blob = ServerBlob(of: data)
        try data.write(to: url, options: .atomic)
        files[blob] = url
        return blob
    }

    /// The writing history without the days' entries for hidden notebooks. A part that can't be read could be about one, and then stays here.
    private static func activity(in root: StorageRoot, hidden: Set<UUID>) -> Data? {
        guard let data = try? Data(contentsOf: root.activityFile), !hidden.isEmpty else { return try? Data(contentsOf: root.activityFile) }
        guard var log = ActivityFile.decode(data), !log.isNewerThanSupported else { return nil }
        for day in log.days.keys { for id in hidden { log.days[day]?.notebooks[id] = nil } }
        log.opaqueDays = [:]
        return try? ActivityFile.encode(log)
    }
}
