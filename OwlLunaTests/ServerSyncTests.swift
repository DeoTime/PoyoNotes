import PencilKit
import SwiftData
import UIKit
import XCTest
@testable import OwlLuna

/// The server's side of the protocol, in memory. Nothing here reaches the network.
private final class FakeServer: @unchecked Sendable {
    struct Asked {
        var method: String
        var path: String
        var query: [String: String]
        var body: Data
        var authorization: String?

        var isUpload: Bool { method == "PUT" && path.hasPrefix("/v1/blobs/") }
        var isPicture: Bool { isUpload && query["offset"] == "0" && body.starts(with: [0x89, 0x50, 0x4E, 0x47]) }
    }

    struct Doc {
        var rev: Int
        var body: Data
        var device: ServerDevice
    }

    private let lock = NSLock()
    let id: String
    var token = "test-token-0000000000000000"
    var code = "ABCD-2345"
    var chunk = 4 << 20
    /// The device whose requests these are.
    var writer = ServerDevice(id: "", name: "This iPad")
    var blobs: [String: Data] = [:]
    var partial: [String: Data] = [:]
    /// By "library", "<id>/view" or "<id>/backup".
    var docs: [String: Doc] = [:]
    /// Each notebook taken away, and whether it was erased for good.
    var deleted: [(id: String, purged: Bool)] = []
    var asked: [Asked] = []
    /// How many pieces to lose the connection in, how many files to find damaged, and how many to lose before a commit.
    var cuts = 0, spoils = 0, losses = 0
    /// Runs before each request is answered.
    var before: @Sendable (URLRequest) async throws -> Void = { _ in }
    private var rev = 0

    init(id: String = "server-1") { self.id = id }

    var client: ServerClient { ServerClient(base: URL(string: "https://notes.example.com")!, token: token, send: send) }

    var send: SolveClient.Send {
        { request in
            try await self.before(request)
            let (status, data) = try self.lock.withLock { try self.reply(to: request) }
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    func doc(_ key: String) throws -> JSONValue { try JSONValue.parse(XCTUnwrap(docs[key], "\(key) isn't on the server").body) }
    func view(_ id: UUID) throws -> JSONValue { try doc("\(id.uuidString.lowercased())/view") }
    func backup(_ id: UUID) throws -> JSONValue { try doc("\(id.uuidString.lowercased())/backup") }
    func has(_ id: UUID) -> Bool { docs.keys.contains { $0.hasPrefix(id.uuidString.lowercased()) } }

    /// Another device's version in the place of what is there.
    func write(_ json: JSONValue, to key: String, by device: ServerDevice) throws {
        rev += 1
        docs[key] = Doc(rev: rev, body: try json.serialized(), device: device)
    }

    private func answer(_ json: [String: Any], _ status: Int = 200) -> (Int, Data) {
        (status, (try? JSONSerialization.data(withJSONObject: json)) ?? Data())
    }

    private func reply(to request: URLRequest) throws -> (Int, Data) {
        let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        let body = request.httpBody ?? Data(), method = request.httpMethod ?? "GET"
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        asked.append(Asked(method: method, path: parts.path, query: query, body: body, authorization: authorization))
        let path = parts.path.split(separator: "/").map(String.init)
        let server = ["id": id, "name": "Study"]
        if path == ["v1", "pair"] {
            guard try JSONValue.parse(body)["code"]?.stringValue == code else { return answer(["error": "bad_code"], 403) }
            return answer(["token": token, "server": server])
        }
        guard authorization == "Bearer \(token)" else { return answer(["error": "unauthorized"], 401) }
        switch (method, path[1]) {
        case ("GET", "hello"):
            return answer(["protocol": 1, "server": server, "rev": rev, "chunk": chunk, "free": 1_000_000])
        case ("GET", "changes"):
            let ids = Set(docs.keys.filter { $0 != "library" }.map { String($0.prefix(36)) }).union(deleted.map(\.id))
            let notebooks = ids.map { id -> [String: Any] in
                let view = docs["\(id)/view"]?.rev ?? 0, backup = docs["\(id)/backup"]?.rev ?? 0
                return ["id": id, "viewRev": view, "backupRev": backup, "deleted": view + backup == 0]
            }
            return answer(["rev": rev, "notebooks": notebooks, "libraryRev": docs["library"]?.rev ?? 0])
        case ("POST", "blobs"):
            let wanted = try JSONValue.parse(body)["blobs"]?.arrayValue?.compactMap { $0["sha256"]?.stringValue } ?? []
            return answer(["missing": wanted.filter { blobs[$0] == nil }.map { ["sha256": $0, "offset": partial[$0]?.count ?? 0] as [String: Any] }])
        case ("PUT", "blobs"):
            return try receive(path[2], query, body)
        case ("GET", "blobs"):
            guard let data = blobs[path[2]] else { return answer(["error": "not_found"], 404) }
            let range = request.value(forHTTPHeaderField: "Range")?.dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) } ?? []
            return range.count == 2 ? (206, data.subdata(in: range[0]..<min(range[1] + 1, data.count))) : (200, data)
        case ("DELETE", _):
            return remove(path[2], request, purging: query["purge"] == "1")
        case ("GET", _):
            guard let doc = docs[path.count == 2 ? path[1] : "\(path[2])/\(path[3])"] else { return answer(["error": "not_found"], 404) }
            return (200, doc.body)
        default:
            return try commit(path.count == 2 ? path[1] : "\(path[2])/\(path[3])", request, body)
        }
    }

    private func receive(_ hash: String, _ query: [String: String], _ body: Data) throws -> (Int, Data) {
        let size = Int(query["size"] ?? "") ?? 0, offset = Int(query["offset"] ?? "") ?? 0
        if let stored = blobs[hash] { return answer(["offset": stored.count, "done": true]) }
        var data = partial[hash] ?? Data()
        guard offset == data.count else { return answer(["error": "offset", "offset": data.count], 409) }
        if cuts > 0 {
            cuts -= 1
            partial[hash] = data + body.prefix(body.count / 2)
            throw URLError(.networkConnectionLost)
        }
        data += body
        guard data.count >= size else {
            partial[hash] = data
            return answer(["offset": data.count, "done": false])
        }
        partial[hash] = nil
        guard spoils == 0, ServerBlob(of: data).sha256 == hash else {
            spoils = max(spoils - 1, 0)
            return answer(["error": "hash"], 422)
        }
        blobs[hash] = data
        return answer(["offset": size, "done": true])
    }

    private func expected(_ request: URLRequest) -> Int? {
        request.value(forHTTPHeaderField: "If-Match").flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "\""))) }
    }

    private func conflict(_ rev: Int, _ device: ServerDevice) -> (Int, Data) {
        answer(["error": "conflict", "rev": rev, "device": ["id": device.id, "name": device.name]], 412)
    }

    private func commit(_ key: String, _ request: URLRequest, _ body: Data) throws -> (Int, Data) {
        if let doc = docs[key], expected(request) != doc.rev { return conflict(doc.rev, doc.device) }
        let named = Self.hashes(in: try JSONValue.parse(body))
        if losses > 0, let first = named.first {
            losses -= 1
            blobs[first] = nil
        }
        let missing = named.filter { blobs[$0] == nil }
        guard missing.isEmpty else { return answer(["error": "missing_blobs", "missing": missing.map { ["sha256": $0, "offset": 0] as [String: Any] }], 409) }
        rev += 1
        docs[key] = Doc(rev: rev, body: body, device: writer)
        return answer(["rev": rev])
    }

    private func remove(_ id: String, _ request: URLRequest, purging: Bool) -> (Int, Data) {
        let own = [docs["\(id)/view"], docs["\(id)/backup"]].compactMap { $0 }
        guard let last = own.max(by: { $0.rev < $1.rev }) else { return answer(["error": "not_found"], 404) }
        guard own.contains(where: { $0.rev == expected(request) }) else { return conflict(last.rev, last.device) }
        rev += 1
        docs["\(id)/view"] = nil
        docs["\(id)/backup"] = nil
        deleted.append((id, purging))
        return answer(["rev": rev])
    }

    static func hashes(in json: JSONValue) -> [String] {
        switch json {
        case .array(let items): items.flatMap(hashes)
        case .object(let object): object["sha256"]?.stringValue.map { [$0] } ?? object.values.flatMap(hashes)
        default: []
        }
    }
}

/// Something set while a pass is running.
private final class Shared<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// The iPad's side of keeping a copy on the user's own server.
@MainActor
final class ServerSyncTests: XCTestCase {
    private let paper = PageDefaults(template: .grid, paperColor: .white, pageSize: .letter)
    private lazy var root = temporaryRoot(self)
    private lazy var server = makeServer()
    private var containers: [ModelContainer] = []

    private func makeServer(_ id: String = "server-1") -> FakeServer {
        let server = FakeServer(id: id)
        server.writer.id = root.deviceID.lowercased()
        return server
    }

    private func ink(_ strokes: Int) -> PKDrawing {
        PKDrawing(strokes: (0..<strokes).map { stroke(from: CGPoint(x: 40, y: 40 + CGFloat($0) * 30), to: CGPoint(x: 200, y: 60 + CGFloat($0) * 30)) })
    }

    private func makeNotebook(_ title: String, text: String = "momentum") async throws -> NotebookManifest {
        let manifest = NotebookManifest(title: title, defaults: paper, pages: [paper.newPage(), paper.newPage()])
        let package = NotebookPackage(root: root, id: manifest.id)
        try await package.create(manifest)
        let receipt = try await package.write(SaveSnapshot(manifest: manifest, ink: [manifest.pages[0].id: ink(1)]))
        try await package.writeText("#ink:none\n\(text)", pageID: manifest.pages[0].id)
        try await package.writeThumbnail(Data([1, 2, 3]), pageID: manifest.pages[0].id, key: "cache")
        return receipt.manifest
    }

    /// An edit as the editor would save it, dated well after the last one whatever the disk's clock can tell apart.
    private func edit(_ id: UUID, title: String? = nil, strokes: Int? = nil) async throws {
        let package = NotebookPackage(root: root, id: id)
        var manifest = try await package.readManifest().manifest
        manifest.modifiedAt = manifest.modifiedAt.addingTimeInterval(60)
        if let title { manifest.title = title }
        _ = try await package.write(SaveSnapshot(manifest: manifest, ink: strokes.map { [manifest.pages[0].id: ink($0)] } ?? [:]))
        try touch(id)
    }

    private func touch(_ id: UUID) throws {
        let url = root.package(id).appending(path: NotebookPackage.manifestFile)
        let date = try XCTUnwrap(url.contentModificationDate).addingTimeInterval(60)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
    }

    private func change(_ id: UUID, _ change: @escaping @Sendable (inout LibraryState) -> Void) async throws {
        _ = try await NotebookPackage(root: root, id: id).updateLibraryState(change)
        try touch(id)
    }

    @discardableResult
    private func pass(_ options: ServerSync.Options = ServerSync.Options(), to other: FakeServer? = nil,
                      isLocked: @escaping @Sendable (UUID) async -> Bool = { _ in false }) async throws -> ServerReport {
        try await ServerSync(root: root, client: (other ?? server).client, options: options, isLocked: isLocked).run()
    }

    private nonisolated static func isUpload(_ request: URLRequest) -> Bool {
        request.httpMethod == "PUT" && request.url?.path().contains("/blobs/") == true
    }

    private func failure(_ work: () async throws -> Void) async -> ServerError? {
        do { try await work(); return nil } catch { return error as? ServerError }
    }

    private func write(_ json: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
    }

    // MARK: What is sent

    func testSendsPicturesWordsAndFiles() async throws {
        let notebook = try await makeNotebook("Mechanics")
        try Data([1]).write(to: root.package(notebook.id).appending(path: "manifest.json.corrupt"))
        let report = try await pass()
        XCTAssertEqual(report.sent, [notebook.id])
        XCTAssertEqual(report.failed, [])

        let view = try server.view(notebook.id), pages = try XCTUnwrap(view["pages"]?.arrayValue)
        XCTAssertEqual(view["title"], .string("Mechanics"))
        XCTAssertEqual(view["deletedAt"], .null)
        XCTAssertEqual(view["modifiedAt"]?.stringValue?.hasSuffix("Z"), true, "a browser reads a date without it as local time")
        XCTAssertEqual(pages.map { $0["id"]?.uuidValue }, notebook.pages.map(\.id))
        XCTAssertEqual(pages.map { $0["text"]?.stringValue }, ["momentum", ""], "the mark of what was read is not part of the words")
        XCTAssertEqual(pages[0]["width"]?.doubleValue, Double(notebook.pages[0].size.width))
        for page in pages {
            XCTAssertEqual(page["image"]?["type"], .string("image/png"))
            let data = try XCTUnwrap(server.blobs[page["image"]?["sha256"]?.stringValue ?? ""])
            XCTAssertEqual(try XCTUnwrap(UIImage(data: data)).size.width, notebook.pages[0].size.width * 2, accuracy: 1)
        }

        let files = try XCTUnwrap(server.backup(notebook.id)["files"]?.objectValue)
        XCTAssertNotNil(files["manifest.json"])
        XCTAssertTrue(files.keys.contains { $0.hasPrefix("ink/") })
        XCTAssertFalse(files.keys.contains { $0.hasPrefix("thumb") || $0.contains(".corrupt") }, "what can be made again, or was set aside, stays here")
    }

    func testNothingIsSentAgainUntilItChanges() async throws {
        let notebook = try await makeNotebook("Mechanics")
        try await pass()
        server.asked = []
        let report = try await pass()
        XCTAssertEqual(report.sent, [])
        XCTAssertEqual(server.asked.map(\.path), ["/v1/hello"])

        let before = try XCTUnwrap(server.view(notebook.id)["pages"]?.arrayValue)
        try await edit(notebook.id, strokes: 3)
        server.asked = []
        try await pass()
        let after = try XCTUnwrap(server.view(notebook.id)["pages"]?.arrayValue)
        XCTAssertNotEqual(before[0]["image"], after[0]["image"])
        XCTAssertEqual(before[1]["image"], after[1]["image"])
        XCTAssertEqual(server.asked.filter(\.isPicture).count, 1, "only the page that was written on is drawn")
    }

    func testANewTitleOrNewWordsSendNoPicture() async throws {
        let notebook = try await makeNotebook("Mechanics")
        try await pass()
        server.asked = []
        try await edit(notebook.id, title: "Waves")
        try await pass()
        XCTAssertEqual(try server.view(notebook.id)["title"], .string("Waves"))

        let package = NotebookPackage(root: root, id: notebook.id)
        try await package.writeText("#ink:none\nfrequency and period", pageID: notebook.pages[1].id)
        try await pass()
        XCTAssertEqual(try server.view(notebook.id)["pages"]?.arrayValue?[1]["text"], .string("frequency and period"))
        XCTAssertEqual(server.asked.filter(\.isPicture).count, 0)
    }

    func testRecordingsStayUnlessTheyAreIncluded() async throws {
        let notebook = try await makeNotebook("Lecture")
        let sound = root.package(notebook.id).appending(path: "assets/lecture.m4a"), picture = root.package(notebook.id).appending(path: "assets/photo.jpg")
        try write("sound", to: sound)
        try write("photo", to: picture)
        try await pass()
        var files = try XCTUnwrap(server.backup(notebook.id)["files"]?.objectValue)
        XCTAssertNil(files["assets/lecture.m4a"])
        XCTAssertNotNil(files["assets/photo.jpg"])
        XCTAssertNil(server.blobs[ServerBlob(of: Data("sound".utf8)).sha256])

        var options = ServerSync.Options()
        options.includesRecordings = true
        try await pass(options)
        files = try XCTUnwrap(server.backup(notebook.id)["files"]?.objectValue)
        XCTAssertNotNil(files["assets/lecture.m4a"])
    }

    func testSendsCoursesHomeworkAndWrongQuestions() async throws {
        let notebook = try await makeNotebook("Quadratics")
        let course = UUID(), unit = UUID(), homework = UUID(), card = UUID()
        try FolderFile(folders: [
            FolderEntry(id: course, name: "Functions", clothRaw: "moss", createdAt: .now, sortIndex: 0),
            FolderEntry(id: unit, name: "Unit 1", clothRaw: "moss", createdAt: .now, sortIndex: 1, parentID: course),
        ]).write(root)
        try await change(notebook.id) { $0.folderID = unit }
        try write("""
        {"homework": [
          {"id": "\(homework.uuidString)", "title": "p. 84", "course": "\(unit.uuidString)", "due": "2027-01-08", "doneAt": "2027-01-06T17:00:00.000", "notebook": "\(notebook.id.uuidString)", "page": "\(notebook.pages[0].id.uuidString)"},
          {"id": "\(UUID().uuidString)", "title": "Worksheet", "due": "2027-02-30", "notebook": "\(UUID().uuidString)"}
        ]}
        """, to: root.library.appending(path: "homework.json"))
        try write("""
        {"version": 1, "cards": [
          {"id": "\(card.uuidString)", "createdAt": "2026-12-20T10:00:00Z", "due": "2026-12-27", "pageID": "\(notebook.pages[0].id.uuidString)",
           "front": {"text": "", "image": "clip.png"}, "back": {"text": "$$x = 2$$"}, "wrong": {"reason": "careless", "latex": "x^2=4", "region": [[0, 0], [10, 10]]}},
          {"id": "\(UUID().uuidString)", "createdAt": "2026-12-20T10:00:00Z", "due": "2026-12-27", "front": {"text": "a"}, "back": {"text": "b"}}
        ]}
        """, to: CardFiles.file(in: root.package(notebook.id)))
        try write("clip", to: CardFiles.imageURL("clip.png", in: root.package(notebook.id)))
        let report = try await pass()
        XCTAssertEqual(report.failed, [])

        let library = try server.doc("library")
        XCTAssertEqual(library["courses"]?.arrayValue?.map { $0["name"]?.stringValue }, ["Functions", "Unit 1"])
        XCTAssertEqual(library["courses"]?.arrayValue?.last?["parentID"], .id(course))
        let items = try XCTUnwrap(library["homework"]?.arrayValue)
        XCTAssertEqual(items[0]["courseID"], .id(course), "homework for a unit is its course's")
        XCTAssertEqual(items[0]["due"], .string("2027-01-08"))
        XCTAssertEqual(items[0]["doneAt"], .string("2027-01-06T17:00:00.000Z"))
        XCTAssertEqual(items[0]["pageID"], .id(notebook.pages[0].id))
        XCTAssertEqual(items[1]["due"], .null, "a day there isn't would have the server turn all of it down")
        XCTAssertEqual(items[1]["notebookID"], .null, "nor is a notebook named that has gone")
        let mistakes = try XCTUnwrap(library["mistakes"]?.arrayValue)
        XCTAssertEqual(mistakes.count, 1)
        XCTAssertEqual(mistakes[0]["id"], .id(card))
        XCTAssertEqual(mistakes[0]["courseID"], .id(course))
        XCTAssertEqual(mistakes[0]["latex"], .string("x^2=4"))
        XCTAssertEqual(mistakes[0]["answer"], .string("$$x = 2$$"))
        XCTAssertEqual(mistakes[0]["reason"], .string("careless"))
        XCTAssertEqual(mistakes[0]["image"]?["sha256"], .string(ServerBlob(of: Data("clip".utf8)).sha256))
        XCTAssertNotNil(library["files"]?["folders.json"])
        XCTAssertNotNil(library["files"]?["homework.json"])
        XCTAssertEqual(try server.view(notebook.id)["courseID"], .id(course))
        XCTAssertEqual(try server.view(notebook.id)["cards"]?.arrayValue?.count, 2)
    }

    // MARK: A line that drops

    func testACutOffUploadCarriesOnFromWhereItStopped() async throws {
        let notebook = try await makeNotebook("Mechanics")
        server.chunk = 5000
        server.cuts = 1
        let error = await failure { try await self.pass() }
        XCTAssertEqual(error, .offline)
        XCTAssertFalse(server.has(notebook.id), "nothing is listed before its files are there")
        let (hash, part) = try XCTUnwrap(server.partial.first)
        XCTAssertGreaterThan(part.count, 0)

        server.asked = []
        let report = try await pass()
        XCTAssertEqual(report.sent, [notebook.id])
        let again = server.asked.filter { $0.path.hasSuffix(hash) }
        XCTAssertEqual(again.first?.query["offset"], "\(part.count)")
        XCTAssertNotNil(server.blobs[hash])
    }

    func testADamagedOrLostFileIsSentAgain() async throws {
        let notebook = try await makeNotebook("Mechanics")
        server.spoils = 1
        server.losses = 2
        let report = try await pass()
        XCTAssertEqual(report.sent, [notebook.id])
        let named = FakeServer.hashes(in: try server.view(notebook.id)) + FakeServer.hashes(in: try server.backup(notebook.id))
        XCTAssertTrue(named.allSatisfy { server.blobs[$0] != nil })
    }

    // MARK: The key to it

    func testTheTokenIsOnlyInTheHeader() async throws {
        _ = try await makeNotebook("Mechanics")
        try await pass()
        for asked in server.asked {
            XCTAssertEqual(asked.authorization, "Bearer \(server.token)")
            XCTAssertFalse(asked.path.contains(server.token) || asked.query.values.contains { $0.contains(server.token) })
            XCTAssertNil(asked.body.range(of: Data(server.token.utf8)))
        }
    }

    func testOnlyASafeAddressIsTaken() {
        XCTAssertEqual(ServerClient.address(" notes.example.com/ ")?.absoluteString, "https://notes.example.com")
        XCTAssertEqual(ServerClient.address("https://example.com:8443/notes")?.absoluteString, "https://example.com:8443/notes")
        for typed in ["", "http://notes.example.com", "ftp://notes.example.com", "https://me:pass@example.com", "https://example.com/?a=b", "two words", "https://"] {
            XCTAssertNil(ServerClient.address(typed), typed)
        }
        XCTAssertEqual(ServerClient.code(" abcd 2345"), "ABCD-2345")
    }

    func testALostTokenStopsAPassAndKeepsWhatIsKnown() async throws {
        let notebook = try await makeNotebook("Mechanics")
        try await pass()
        let known = ServerState.read(root), token = server.token
        try await edit(notebook.id, title: "Waves")
        // Taken away once the pass has begun.
        server.before = { [server] request in if request.httpMethod == "PUT" { server.token = "another-token" } }
        let client = server.client
        let error = await failure { _ = try await ServerSync(root: self.root, client: client).run() }
        XCTAssertEqual(error, .notPaired)
        XCTAssertEqual(ServerState.read(root)[notebook.id]?.view, known[notebook.id]?.view)
        server.before = { _ in }
        server.token = token
        let report = try await pass()
        XCTAssertEqual(report.sent, [notebook.id])
    }

    // MARK: Locked notebooks

    func testNothingOfALockedNotebookIsSent() async throws {
        let open = try await makeNotebook("Mechanics")
        let shut = try await makeNotebook("Private diary", text: "hidden words")
        let package = root.package(shut.id)
        try write("""
        {"version": 1, "cards": [{"id": "\(UUID().uuidString)", "createdAt": "2026-12-20T10:00:00Z", "due": "2026-12-27", "front": {"text": "hidden question", "image": "clip.png"},
          "back": {"text": "hidden answer"}, "wrong": {"latex": "hidden latex"}}]}
        """, to: CardFiles.file(in: package))
        try write("hidden clip", to: CardFiles.imageURL("clip.png", in: package))
        try write("""
        {"homework": [{"id": "\(UUID().uuidString)", "title": "hidden homework", "notebook": "\(shut.id.uuidString)"}]}
        """, to: root.library.appending(path: "homework.json"))
        var log = ActivityLog()
        log.days["2026-12-20"] = DayActivity(notebooks: [shut.id: [shut.pages[0].id], open.id: [open.pages[0].id]])
        try ActivityFile.write(log, to: root)
        try await change(shut.id) { $0.isLocked = true }

        let report = try await pass()
        XCTAssertEqual(report.sent, [open.id])
        XCTAssertEqual(report.locked, 1)
        XCTAssertNotNil(try server.doc("library")["files"]?["activity.json"])
        let files = LibrarySync.files(in: package).values.compactMap { try? Data(contentsOf: $0) }
        for asked in server.asked {
            XCTAssertFalse(asked.path.lowercased().contains(shut.id.uuidString.lowercased()))
            let words = String(decoding: asked.body, as: UTF8.self).lowercased()
            for secret in ["hidden", "private diary", shut.id.uuidString.lowercased(), shut.pages[0].id.uuidString.lowercased()] {
                XCTAssertFalse(words.contains(secret), "\(secret) left the iPad in \(asked.path)")
            }
            XCTAssertFalse(files.contains(asked.body))
        }
    }

    func testTheLibrarysWordOnALockIsEnough() async throws {
        let notebook = try await makeNotebook("Private diary")
        let report = try await pass(isLocked: { $0 == notebook.id })
        XCTAssertEqual(report.locked, 1)
        XCTAssertFalse(server.has(notebook.id))
        XCTAssertFalse(server.asked.contains { $0.isUpload })
    }

    func testLockingErasesTheCopyOnce() async throws {
        let notebook = try await makeNotebook("Private diary")
        try await pass()
        XCTAssertTrue(server.has(notebook.id))
        try await change(notebook.id) { $0.isLocked = true }
        let report = try await pass()
        XCTAssertEqual(report.purged, [notebook.id])
        XCTAssertEqual(server.deleted.map(\.purged), [true])
        XCTAssertFalse(server.has(notebook.id))
        try await pass()
        XCTAssertEqual(server.deleted.count, 1)

        try await change(notebook.id) { $0.isLocked = false }
        try await pass()
        XCTAssertTrue(server.has(notebook.id), "unlocked, it is sent again")
    }

    func testALockSetWhileANotebookIsSentStopsIt() async throws {
        let notebook = try await makeNotebook("Private diary")
        let locked = Shared(false)
        server.chunk = 5000
        server.before = { request in if ServerSyncTests.isUpload(request) { locked.value = true } }
        let report = try await pass(isLocked: { _ in locked.value })
        XCTAssertEqual(report.sent, [])
        XCTAssertEqual(report.locked, 1)
        XCTAssertEqual(server.asked.filter(\.isUpload).count, 1, "not one piece more")
        XCTAssertFalse(server.has(notebook.id))
    }

    // MARK: Deleting

    func testDeletesWhatWasDeletedHere() async throws {
        let notebook = try await makeNotebook("Mechanics"), other = try await makeNotebook("Waves")
        try await pass()
        try await change(notebook.id) { $0.deletedAt = .now }
        try await pass()
        XCTAssertNotNil(try server.view(notebook.id)["deletedAt"]?.stringValue, "Recently Deleted is said, not done")

        try root.removePackage(notebook.id)
        let report = try await pass()
        XCTAssertEqual(report.deleted, [notebook.id])
        XCTAssertEqual(server.deleted.map(\.purged), [false], "the server can still bring it back")
        XCTAssertTrue(server.has(other.id))
        try await pass()
        XCTAssertEqual(server.deleted.count, 1)
    }

    func testManyDeletesAtOnceWaitForAWord() async throws {
        var ids: [UUID] = []
        for title in ["One", "Two", "Three", "Four"] { ids.append(try await makeNotebook(title).id) }
        try await pass()
        for id in ids.prefix(3) { try root.removePackage(id) }
        var report = try await pass()
        XCTAssertEqual(Set(report.held), Set(ids.prefix(3)))
        XCTAssertEqual(server.deleted.count, 0)

        var options = ServerSync.Options()
        options.forgetting = [ids[0]]
        options.lettingGo = [ids[1], ids[2]]
        report = try await pass(options)
        XCTAssertEqual(report.held, [])
        XCTAssertEqual(Set(report.deleted), [ids[1], ids[2]])
        XCTAssertTrue(server.has(ids[0]))
        report = try await pass()
        XCTAssertEqual(report.held, [], "it isn't asked about again")
        XCTAssertTrue(server.has(ids[0]))
    }

    func testAMissingLibraryDeletesNothing() async throws {
        let notebook = try await makeNotebook("Mechanics")
        try await pass()
        try FileManager.default.removeItem(at: root.library)
        let report = try await pass()
        XCTAssertEqual(report.deleted, [])
        XCTAssertEqual(server.deleted.count, 0)
        XCTAssertTrue(server.has(notebook.id))
    }

    func testAnotherServerIsOnlyAddedTo() async throws {
        let kept = try await makeNotebook("Mechanics"), gone = try await makeNotebook("Waves")
        try await pass()
        let other = makeServer("server-2")
        try other.write(server.view(gone.id), to: "\(gone.id.uuidString.lowercased())/view", by: ServerDevice(id: "other", name: "Other iPad"))
        try root.removePackage(gone.id)
        let report = try await pass(to: other)
        XCTAssertEqual(report.sent, [kept.id])
        XCTAssertEqual(report.held, [])
        XCTAssertEqual(other.deleted.count, 0, "what was sent to the last server says nothing about this one")
    }

    // MARK: Changes in the middle of it, and other devices

    func testANotebookChangedDuringAPassIsSentWholeAndThenAgain() async throws {
        let notebook = try await makeNotebook("Mechanics")
        let file = root.package(notebook.id).appending(path: NotebookPackage.manifestFile)
        let first = ServerBlob(of: try Data(contentsOf: file))
        let edited = Shared(false), package = NotebookPackage(root: root, id: notebook.id), drawing = ink(4)
        server.before = { request in
            guard ServerSyncTests.isUpload(request), !edited.value else { return }
            edited.value = true
            var manifest = try await package.readManifest().manifest
            manifest.modifiedAt = manifest.modifiedAt.addingTimeInterval(60)
            manifest.title = "Waves"
            _ = try await package.write(SaveSnapshot(manifest: manifest, ink: [manifest.pages[0].id: drawing]))
        }
        try await pass()
        XCTAssertTrue(edited.value)
        XCTAssertEqual(try server.view(notebook.id)["title"], .string("Mechanics"), "the notebook as it was when the pass took it")
        XCTAssertEqual(ServerBlob(json: try server.backup(notebook.id)["files"]?["manifest.json"]), first)

        let report = try await pass()
        XCTAssertEqual(report.sent, [notebook.id])
        XCTAssertEqual(try server.view(notebook.id)["title"], .string("Waves"))
        XCTAssertEqual(ServerBlob(json: try server.backup(notebook.id)["files"]?["manifest.json"]), ServerBlob(of: try Data(contentsOf: file)))
    }

    func testABusyNotebookIsLeftForLater() async throws {
        let notebook = try await makeNotebook("Mechanics")
        let report = try await ServerSync(root: root, client: server.client, hold: { _ in nil }).run()
        XCTAssertEqual(report.waiting, [notebook.id])
        XCTAssertFalse(server.has(notebook.id))
        let next = try await pass()
        XCTAssertEqual(next.sent, [notebook.id])
    }

    func testAnotherDevicesVersionIsAskedAbout() async throws {
        let notebook = try await makeNotebook("Mechanics"), key = "\(notebook.id.uuidString.lowercased())/backup"
        try await pass()
        var theirs = try XCTUnwrap(server.backup(notebook.id).objectValue)
        theirs["modifiedAt"] = .string("2027-01-01T00:00:00.000Z")
        try server.write(.object(theirs), to: key, by: ServerDevice(id: "other", name: "Other iPad"))
        try await edit(notebook.id, strokes: 2)
        var report = try await pass()
        XCTAssertEqual(report.conflicts, [notebook.id: "Other iPad"])
        XCTAssertEqual(report.sent, [])
        XCTAssertEqual(try server.doc(key), .object(theirs), "nothing is written over unseen")

        server.asked = []
        report = try await pass()
        XCTAssertEqual(report.conflicts, [notebook.id: "Other iPad"])
        XCTAssertFalse(server.asked.contains { $0.method == "PUT" }, "and nothing more of it is sent until there is an answer")

        var options = ServerSync.Options()
        options.keeping = [notebook.id]
        report = try await pass(options)
        XCTAssertEqual(report.conflicts, [:])
        XCTAssertEqual(report.sent, [notebook.id])
        XCTAssertNotEqual(try server.doc(key), .object(theirs))
    }

    func testTheSameNotebookFromAnotherDeviceIsTakenOver() async throws {
        let notebook = try await makeNotebook("Mechanics")
        try await pass()
        for key in server.docs.keys { server.docs[key]?.device = ServerDevice(id: "old", name: "Old iPad") }
        // As on a new iPad that was restored from the server, which has sent nothing yet.
        try FileManager.default.removeItem(at: ServerState.file(root))
        let report = try await pass()
        XCTAssertEqual(report.conflicts, [:])
        XCTAssertEqual(report.sent, [notebook.id])
    }

    func testTheLibraryOfAnotherDeviceIsAskedAbout() async throws {
        _ = try await makeNotebook("Mechanics")
        let theirs = JSONValue.object(["courses": .array([]), "homework": .array([]), "mistakes": .array([]), "files": .object([:]), "from": .string("there")])
        try server.write(theirs, to: "library", by: ServerDevice(id: "other", name: "Other iPad"))
        var report = try await pass()
        XCTAssertEqual(report.libraryConflict, "Other iPad")
        XCTAssertEqual(try server.doc("library"), theirs)
        var options = ServerSync.Options()
        options.replacingLibrary = true
        report = try await pass(options)
        XCTAssertNil(report.libraryConflict)
        XCTAssertNotEqual(try server.doc("library"), theirs)
    }

    func testTheStateSurvivesAndADamagedOneStartsAgain() async throws {
        let notebook = try await makeNotebook("Mechanics")
        try await pass()
        let state = ServerState.read(root)
        XCTAssertEqual(state.ids, [notebook.id])
        try state.write(root)
        XCTAssertEqual(ServerState.read(root), state)

        try Data("{".utf8).write(to: ServerState.file(root))
        XCTAssertEqual(ServerState.read(root), ServerState())
        server.asked = []
        let report = try await pass()
        XCTAssertEqual(report.sent, [notebook.id])
        XCTAssertEqual(server.asked.filter(\.isUpload).count, 0, "the server has all of it already")
    }

    // MARK: Bringing back

    private func makeStore() throws -> LibraryStore {
        let schema = LibraryIndex.schema
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        containers.append(container)
        return LibraryStore(root: temporaryRoot(self), context: container.mainContext)
    }

    private func pages(of id: UUID, in root: StorageRoot) -> [String: Data] {
        LibrarySync.files(in: root.package(id)).filter { $0.key.hasPrefix("ink/") || $0.key.hasPrefix("text/") }.compactMapValues { try? Data(contentsOf: $0) }
    }

    func testRestoresANotebookToAnEmptyLibrary() async throws {
        let notebook = try await makeNotebook("Mechanics")
        try await pass()
        let store = try makeStore()
        let copies = try await ServerRestore.copies(from: server.client)
        XCTAssertEqual(copies.notebooks.map(\.title), ["Mechanics"])
        XCTAssertGreaterThan(copies.size, 0)

        let archive = try await ServerRestore.backup(of: copies, from: server.client, root: store.root, chunk: 1000)
        defer { ExportFolder.discard([archive]) }
        let summary = try await store.restoreBackup(from: archive)
        XCTAssertEqual(summary.added, 1)
        XCTAssertFalse(pages(of: notebook.id, in: root).isEmpty)
        XCTAssertEqual(pages(of: notebook.id, in: store.root), pages(of: notebook.id, in: root))

        ServerRestore.clear(store.root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ServerRestore.folder(store.root).path(percentEncoded: false)))
    }

    func testRestoringOverAChangedNotebookAddsACopy() async throws {
        let notebook = try await makeNotebook("Mechanics")
        try await pass()
        let store = try makeStore()
        let copies = try await ServerRestore.copies(from: server.client, only: notebook.id)
        XCTAssertEqual(copies.library, [:])
        let first = try await ServerRestore.backup(of: copies, from: server.client, root: store.root)
        defer { ExportFolder.discard([first]) }
        _ = try await store.restoreBackup(from: first)

        try await edit(notebook.id, strokes: 5)
        try await pass()
        let newer = try await ServerRestore.copies(from: server.client, only: notebook.id)
        let second = try await ServerRestore.backup(of: newer, from: server.client, root: store.root)
        defer { ExportFolder.discard([second]) }
        let summary = try await store.restoreBackup(from: second)
        XCTAssertEqual(summary.copies, 1)
        XCTAssertEqual(store.root.packageIDs().count, 2)
    }

    func testADamagedOrStrangeFileStopsARestore() async throws {
        let notebook = try await makeNotebook("Mechanics"), empty = temporaryRoot(self)
        try await pass()
        let copies = try await ServerRestore.copies(from: server.client)
        let blob = try XCTUnwrap(copies.notebooks[0].files["manifest.json"]), good = try XCTUnwrap(server.blobs[blob.sha256])
        server.blobs[blob.sha256] = Data(repeating: 0, count: blob.size)
        let client = server.client
        var error = await failure { _ = try await ServerRestore.backup(of: copies, from: client, root: empty) }
        XCTAssertEqual(error, .damaged)
        XCTAssertEqual(empty.packageIDs(), [])
        server.blobs[blob.sha256] = good
        let archive = try await ServerRestore.backup(of: copies, from: client, root: empty)
        ExportFolder.discard([archive])

        for path in ["../manifest.json", "/manifest.json", "ink//page"] {
            try server.write(.object(["files": .object(["manifest.json": blob.json, path: blob.json])]), to: "\(notebook.id.uuidString.lowercased())/backup",
                             by: server.writer)
            error = await failure { _ = try await ServerRestore.copies(from: client) }
            XCTAssertEqual(error, .damaged, path)
        }
    }

    // MARK: The center

    private func makeCenter(_ kept: Shared<Data?>) throws -> ServerCenter {
        let suite = "owlluna-tests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let vault = ServerVault(read: { kept.value }, write: { kept.value = $0; return true }, remove: { kept.value = nil })
        return ServerCenter(root: root, defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), vault: vault, send: server.send)
    }

    func testPairsSendsAndForgets() async throws {
        let notebook = try await makeNotebook("Mechanics")
        let kept = Shared<Data?>(nil), center = try makeCenter(kept)
        await center.sendNow()
        XCTAssertEqual(server.asked.count, 0, "nothing goes anywhere before a server is connected")
        XCTAssertFalse(center.includesRecordings)

        var error = await failure { try await center.pair("http://notes.example.com", code: "ABCD-2345") }
        XCTAssertEqual(error, .badAddress)
        error = await failure { try await center.pair("notes.example.com", code: "ZZZZ-9999") }
        XCTAssertEqual(error, .badCode)
        XCTAssertNil(kept.value)

        try await center.pair("notes.example.com", code: "abcd2345")
        XCTAssertEqual(center.pairing?.name, "Study")
        XCTAssertNotNil(kept.value)
        await center.sendNow()
        XCTAssertTrue(server.has(notebook.id))
        XCTAssertNil(center.lastError)
        XCTAssertNotNil(center.lastSent)
        XCTAssertEqual(try makeCenter(kept).pairing, center.pairing, "it is remembered")

        center.disconnect()
        XCTAssertNil(center.pairing)
        XCTAssertNil(kept.value)
        XCTAssertTrue(server.has(notebook.id), "what was sent stays there")
    }

    func testALostTokenAsksToConnectAgain() async throws {
        let notebook = try await makeNotebook("Mechanics")
        let center = try makeCenter(Shared<Data?>(nil))
        try await center.pair("notes.example.com", code: server.code)
        await center.sendNow()
        server.token = "another-token-00000000000000"
        await center.sendNow()
        XCTAssertTrue(center.needsPairing)
        XCTAssertNotNil(center.lastError)
        server.asked = []
        center.schedule(after: .zero)
        XCTAssertFalse(center.hasWaiting)
        await center.sendNow()
        XCTAssertEqual(server.asked.count, 0, "a token that isn't known is not tried again and again")

        try await edit(notebook.id, title: "Waves")
        try await center.pair("notes.example.com", code: server.code)
        await center.sendNow()
        XCTAssertFalse(center.needsPairing)
        XCTAssertEqual(try server.view(notebook.id)["title"], .string("Waves"))
    }

    func testAFailureWaitsLongerEachTime() {
        XCTAssertEqual((1...7).map { ServerCenter.backoff(after: $0) }, [30, 60, 120, 240, 480, 900, 900].map { Duration.seconds($0) })
        XCTAssertEqual(ServerCenter.backoff(after: 100), .seconds(900))
        XCTAssertEqual(ServerCenter.backoff(after: 1, asked: 120), .seconds(120))
        XCTAssertEqual(ServerCenter.backoff(after: 3, asked: 5), .seconds(120))
    }
}
