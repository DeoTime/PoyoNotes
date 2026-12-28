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
        /// Which revision it says it replaces.
        var precondition: String?

        var isUpload: Bool { method == "PUT" && path.hasPrefix("/v1/blobs/") }
        var isPicture: Bool { isUpload && query["offset"] == "0" && body.starts(with: [0x89, 0x50, 0x4E, 0x47]) }
    }

    struct Doc {
        var rev: Int
        var body: Data
        var device: ServerDevice
    }

    private let lock = NSLock()
    /// A new one is what the real server takes after `check --drop` and `renew`.
    var id: String
    var token = "test-token-0000000000000000"
    var code = "ABCD-2345"
    var chunk = 4 << 20
    /// The device whose requests these are.
    var writer = ServerDevice(id: "", name: "This iPad")
    var blobs: [String: Data] = [:]
    var partial: [String: Data] = [:]
    /// By "library", "<id>/view" or "<id>/backup".
    var docs: [String: Doc] = [:]
    /// The library's replaced versions, which a purge erases.
    var oldLibraries: [Data] = []
    /// Each notebook taken away, and whether it was erased for good.
    var deleted: [(id: String, purged: Bool)] = []
    /// Every purge that was asked for, of a notebook that was never here too.
    var purges: [String] = []
    var asked: [Asked] = []
    /// The PDFs computers sent, and what was said of each: "" when it came in.
    var parcels: [ServerParcel] = [], finished: [UUID: String] = [:]
    var hasInbox = true
    /// What a computer asked for with Sync Now, and what was said of each: "" when all of it went.
    private var wish: UUID?, granted: [UUID: String] = [:]
    /// How many pieces to lose the connection in, how many files to find damaged, and how many to lose before a commit.
    var cuts = 0, spoils = 0, losses = 0
    /// What a pairing is refused with, and how many seconds the answer says to wait.
    var refusal: Int?, retryAfter: Int?
    /// Runs before each request is answered.
    var before: @Sendable (URLRequest) async throws -> Void = { _ in }
    var rev = 0
    /// The library that is here names something that was purged, so it isn't kept once the next one comes.
    private var isLibraryStale = false

    init(id: String = "server-1") { self.id = id }

    var client: ServerClient { ServerClient(base: URL(string: "https://notes.example.com")!, token: token, send: send) }

    var send: SolveClient.Send {
        { request in
            try await self.before(request)
            let ((status, data), wait) = try self.lock.withLock { (try self.reply(to: request), self.retryAfter) }
            let headers = [429, 503].contains(status) ? wait.map { ["Retry-After": "\($0)"] } : nil
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
    }

    func doc(_ key: String) throws -> JSONValue { try JSONValue.parse(XCTUnwrap(docs[key], "\(key) isn't on the server").body) }
    func view(_ id: UUID) throws -> JSONValue { try doc("\(id.uuidString.lowercased())/view") }
    func backup(_ id: UUID) throws -> JSONValue { try doc("\(id.uuidString.lowercased())/backup") }
    func has(_ id: UUID) -> Bool { docs.keys.contains { $0.hasPrefix(id.uuidString.lowercased()) } }

    /// Safe while requests are being answered.
    func outcome(of parcel: UUID) -> String? { lock.withLock { finished[parcel] } }
    func ask(_ wish: UUID) { lock.withLock { self.wish = wish } }
    func add(_ parcel: ServerParcel, _ data: Data) {
        lock.withLock {
            blobs[parcel.blob.sha256] = data
            parcels.append(parcel)
        }
    }
    func answer(to wish: UUID) -> String? { lock.withLock { granted[wish] } }
    func timesAsked(_ path: String) -> Int { lock.withLock { asked.count { $0.path == path } } }
    /// How often a PDF was asked for without waiting for one.
    var timesAskedAtOnce: Int { lock.withLock { asked.count { $0.path == "/v1/inbox/take" && $0.query["wait"] == "0" } } }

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
        let precondition = request.value(forHTTPHeaderField: "If-Match") ?? request.value(forHTTPHeaderField: "If-None-Match")
        asked.append(Asked(method: method, path: parts.path, query: query, body: body, authorization: authorization, precondition: precondition))
        let path = parts.path.split(separator: "/").map(String.init)
        let server = ["id": id, "name": "Study"]
        if path == ["v1", "pair"] {
            if let refusal { return answer(["error": refusal == 429 ? "too_many" : "unreachable"], refusal) }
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
        case ("POST", "inbox") where !hasInbox:
            return answer(["error": "not_found"], 404)
        case ("POST", "inbox") where path[2] == "take":
            let files = parcels.map { parcel -> [String: Any] in
                let course: Any = parcel.courseID?.uuidString.lowercased() ?? NSNull()
                return ["id": parcel.id.uuidString.lowercased(), "name": parcel.name, "courseID": course, "sha256": parcel.blob.sha256, "size": parcel.blob.size]
            }
            guard let wish, query["sync"] == "1" else { return answer(["files": files]) }
            return answer(["files": files, "sync": wish.uuidString.lowercased()])
        case ("POST", "sync"):
            if let id = UUID(uuidString: path[2]) { granted[id] = try JSONValue.parse(body)["problem"]?.stringValue ?? "" }
            wish = nil
            return answer([:])
        case ("POST", "inbox"):
            guard let index = parcels.firstIndex(where: { $0.id == UUID(uuidString: path[2]) }) else { return answer(["error": "not_found"], 404) }
            finished[parcels.remove(at: index).id] = try JSONValue.parse(body)["problem"]?.stringValue ?? ""
            return answer([:])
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
        guard asked.last?.precondition != nil else { return answer(["error": "precondition_required"], 428) }
        let isSame = docs[key]?.body == body
        if let doc = docs[key], !isSame, expected(request) != doc.rev { return conflict(doc.rev, doc.device) }
        let named = Self.hashes(in: try JSONValue.parse(body))
        if losses > 0, let first = named.first {
            losses -= 1
            blobs[first] = nil
        }
        let missing = named.filter { blobs[$0] == nil }
        guard missing.isEmpty else { return answer(["error": "missing_blobs", "missing": missing.map { ["sha256": $0, "offset": 0] as [String: Any] }], 409) }
        // The same again makes no new revision, whoever sends it.
        if isSame, let doc = docs[key] { return answer(["rev": doc.rev]) }
        if key == "library" {
            if isLibraryStale { oldLibraries = [] } else if let old = docs[key] { oldLibraries.append(old.body) }
            isLibraryStale = false
        }
        rev += 1
        docs[key] = Doc(rev: rev, body: body, device: writer)
        return answer(["rev": rev])
    }

    private func remove(_ id: String, _ request: URLRequest, purging: Bool) -> (Int, Data) {
        let hasExpected = asked.last?.precondition != nil
        guard purging || hasExpected else { return answer(["error": "precondition_required"], 428) }
        let own = [docs["\(id)/view"], docs["\(id)/backup"]].compactMap { $0 }
        let last = own.max { $0.rev < $1.rev }
        if let last, hasExpected, !own.contains(where: { $0.rev == expected(request) }) { return conflict(last.rev, last.device) }
        docs["\(id)/view"] = nil
        docs["\(id)/backup"] = nil
        if purging {
            purges.append(id)
            oldLibraries = []
            isLibraryStale = true
            // Whatever is in no list goes along, half files too.
            let named = Set(docs.values.flatMap { doc in (try? JSONValue.parse(doc.body)).map(Self.hashes) ?? [] })
            blobs = blobs.filter { named.contains($0.key) }
            partial = [:]
        }
        guard last != nil else { return deleted.contains { $0.id == id } ? answer(["rev": rev]) : answer(["error": "not_found"], 404) }
        rev += 1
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
        {"homework": [{"id": "\(UUID().uuidString)", "title": "hidden homework", "notebook": "\(shut.id.uuidString)"},
          {"id": "\(UUID().uuidString)", "title": "moved", "notebook": "\(open.id.uuidString)", "check": {"notebook": "\(shut.id.uuidString)", "mistakes": [{"why": "hidden mistake"}]}}]}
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
        XCTAssertEqual(server.purges, [notebook.id.uuidString.lowercased()], "the piece that had gone is in no list there")
        XCTAssertNil(server.asked.last { $0.method == "DELETE" }?.precondition)
        XCTAssertEqual(server.partial.count + server.blobs.count, 0)
    }

    /// A flashcard made from a wrong question, with a clipping.
    private func addWrongQuestion(to id: UUID, latex: String) throws {
        try write("""
        {"version": 1, "cards": [{"id": "\(UUID().uuidString)", "createdAt": "2026-12-20T10:00:00Z", "due": "2026-12-27", "front": {"text": "", "image": "clip.png"},
          "back": {"text": "an answer"}, "wrong": {"latex": "\(latex)"}}]}
        """, to: CardFiles.file(in: root.package(id)))
        try write("clip of \(latex)", to: CardFiles.imageURL("clip.png", in: root.package(id)))
    }

    func testALockBeforeItsTurnErasesWhatTheLibrarySaidOfIt() async throws {
        let notebook = try await makeNotebook("Private diary"), clip = ServerBlob(of: Data("clip of secret".utf8)).sha256
        try addWrongQuestion(to: notebook.id, latex: "secret")
        let locked = Shared(false)
        // The library goes first, and the lock comes as it arrives.
        server.before = { request in if request.httpMethod == "PUT", request.url?.path().hasSuffix("/library") == true { locked.value = true } }
        let isLocked: @Sendable (UUID) async -> Bool = { _ in locked.value }
        var report = try await pass(isLocked: isLocked)
        XCTAssertEqual(report.sent, [])
        XCTAssertEqual(report.purged, [notebook.id])
        XCTAssertEqual(server.purges, [notebook.id.uuidString.lowercased()])

        report = try await pass(isLocked: isLocked)
        XCTAssertEqual(server.purges.count, 1, "once is enough")
        XCTAssertEqual(try server.doc("library")["mistakes"], .array([]))
        XCTAssertEqual(server.oldLibraries, [], "the version that names it isn't kept")
        XCTAssertNil(ServerState.read(root)[notebook.id])

        // Unlocked, its question goes with the library again, and it is locked again before its turn.
        locked.value = false
        report = try await pass(isLocked: isLocked)
        XCTAssertEqual(report.purged, [notebook.id])
        XCTAssertEqual(server.purges.count, 2)
        try await pass(isLocked: isLocked)
        XCTAssertEqual(server.oldLibraries, [])
        XCTAssertFalse(FakeServer.hashes(in: try server.doc("library")).contains(clip))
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

    func testNotebooksThatWereNeverSentGoWithoutAQuestion() async throws {
        var ids: [UUID] = []
        for title in ["One", "Two", "Three", "Four"] {
            let id = try await makeNotebook(title).id
            try addWrongQuestion(to: id, latex: title)
            ids.append(id)
        }
        // Only the library has gone, which names them all.
        var report = try await ServerSync(root: root, client: server.client, hold: { _ in nil }).run()
        XCTAssertEqual(Set(report.waiting), Set(ids))
        XCTAssertEqual(ServerState.read(root).ids, Set(ids))
        for id in ids.prefix(3) { try root.removePackage(id) }
        report = try await pass()
        XCTAssertEqual(report.held, [], "the server has none of them to delete")
        XCTAssertEqual(report.deleted, [])
        XCTAssertEqual(report.sent, [ids[3]])
        XCTAssertEqual(ServerState.read(root).ids, [ids[3]])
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

    // MARK: A server that has lost something

    func testAServerPutBackFromACopyIsSentWhatItLacks() async throws {
        let first = try await makeNotebook("Mechanics"), second = try await makeNotebook("Waves")
        try await pass()
        // The copy was made in the middle of the first pass, when only the library had gone.
        server.docs = server.docs.filter { $0.key == "library" }
        server.rev = try XCTUnwrap(server.docs["library"]).rev
        server.blobs = [:]
        var report = try await pass()
        XCTAssertEqual(Set(report.sent), [first.id, second.id])
        XCTAssertTrue(server.has(first.id) && server.has(second.id))

        let copy = (docs: server.docs, blobs: server.blobs, rev: server.rev)
        try await edit(first.id, title: "Optics", strokes: 3)
        try await pass()
        (server.docs, server.blobs, server.rev) = copy
        XCTAssertEqual(try server.view(first.id)["title"], .string("Mechanics"))
        report = try await pass()
        XCTAssertEqual(try server.view(first.id)["title"], .string("Optics"))
        XCTAssertEqual(report.conflicts, [:], "what is there came from this device")
        server.asked = []
        try await pass()
        XCTAssertEqual(server.asked.map(\.path), ["/v1/hello"], "and that is all of it")
    }

    func testAFileTheServerDroppedIsSentAgain() async throws {
        let notebook = try await makeNotebook("Mechanics")
        try await pass()
        let known = server.rev
        let ink = try XCTUnwrap(server.backup(notebook.id)["files"]?.objectValue?.first { $0.key.hasPrefix("ink/") }?.value["sha256"]?.stringValue)
        server.blobs[ink] = nil
        server.id = "server-1-renewed"
        server.asked = []
        let report = try await pass()
        XCTAssertEqual(report.sent, [notebook.id])
        XCTAssertNotNil(server.blobs[ink])
        XCTAssertEqual(server.asked.filter(\.isUpload).count, 1, "and nothing the server still has")
        XCTAssertEqual(server.rev, known, "the same again is no new revision")
    }

    func testANotebookLockedSinceIsErasedFromAServerPutBack() async throws {
        let sent = try await makeNotebook("Private diary"), named = try await makeNotebook("Another"), never = try await makeNotebook("Never sent")
        try addWrongQuestion(to: named.id, latex: "secret")
        try await pass(isLocked: { $0 == never.id })
        // It has the pages of one, and of the other only what the library says.
        server.docs = server.docs.filter { !$0.key.hasPrefix(named.id.uuidString.lowercased()) }
        server.id = "server-1-renewed"
        let report = try await pass(isLocked: { _ in true })
        XCTAssertEqual(Set(report.purged), [sent.id, named.id])
        XCTAssertFalse(server.purges.contains(never.id.uuidString.lowercased()), "the server never hears of this one")
        XCTAssertEqual(try server.doc("library")["mistakes"], .array([]))
        XCTAssertEqual(server.oldLibraries, [])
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

    func testAnotherDeviceThatOnlySentItBackIsNoConflict() async throws {
        let notebook = try await makeNotebook("Mechanics"), id = notebook.id.uuidString.lowercased()
        try await pass()
        // Restored from the server, it sends the same pages, though it reads the words and draws the pages a little differently.
        let other = ServerDevice(id: "other", name: "Other iPad")
        var view = try XCTUnwrap(server.view(notebook.id).objectValue), backup = try XCTUnwrap(server.backup(notebook.id).objectValue)
        var files = try XCTUnwrap(backup["files"]?.objectValue)
        view["title"] = .string("Mechanics, read elsewhere")
        let manifest = try XCTUnwrap(files["manifest.json"])
        files["text/\(notebook.pages[1].id.uuidString).txt"] = manifest
        backup["files"] = .object(files)
        try server.write(.object(view), to: "\(id)/view", by: other)
        try server.write(.object(backup), to: "\(id)/backup", by: other)

        try await edit(notebook.id, title: "Waves", strokes: 2)
        var report = try await pass()
        XCTAssertEqual(report.conflicts, [:])
        XCTAssertEqual(report.sent, [notebook.id])
        XCTAssertEqual(try server.view(notebook.id)["title"], .string("Waves"))

        // Once it writes in it, it is one.
        backup["modifiedAt"] = .string("2027-01-01T00:00:00.000Z")
        try server.write(.object(backup), to: "\(id)/backup", by: other)
        try await edit(notebook.id, strokes: 3)
        report = try await pass()
        XCTAssertEqual(report.conflicts, [notebook.id: "Other iPad"])
    }

    func testAFolderThatMovesTakesItsNotebooksToTheOtherCourse() async throws {
        let notebook = try await makeNotebook("Limits"), calculus = UUID(), physics = UUID(), unit = UUID()
        func file(_ parent: UUID?) throws {
            var folders = [FolderEntry(id: calculus, name: "Calculus", clothRaw: "moss", createdAt: .now, sortIndex: 0),
                           FolderEntry(id: physics, name: "Physics", clothRaw: "moss", createdAt: .now, sortIndex: 1)]
            folders.append(FolderEntry(id: unit, name: "Unit 1", clothRaw: "moss", createdAt: .now, sortIndex: 2, parentID: parent))
            try FolderFile(folders: folders).write(root)
        }
        try file(calculus)
        try await change(notebook.id) { $0.folderID = unit }
        try await pass()
        XCTAssertEqual(try server.view(notebook.id)["courseID"], .id(calculus))
        for (parent, course) in [(physics, physics), (nil, unit)] as [(UUID?, UUID)] {
            try file(parent)
            server.asked = []
            let report = try await pass()
            XCTAssertEqual(report.sent, [notebook.id])
            XCTAssertEqual(try server.view(notebook.id)["courseID"], .id(course))
            XCTAssertEqual(server.asked.filter(\.isPicture).count, 0)
            XCTAssertFalse(server.asked.contains { $0.method == "PUT" && $0.path.hasSuffix("/backup") }, "only what a computer reads has changed")
        }
        let last = try await pass()
        XCTAssertEqual(last.sent, [])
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

    func testARestoreStoppedOnceTheFilesAreHereMakesNoBackup() async throws {
        _ = try await makeNotebook("Mechanics")
        try await pass()
        let copies = try await ServerRestore.copies(from: server.client), client = server.client, empty = temporaryRoot(self)
        let task = Task {
            try await ServerRestore.backup(of: copies, from: client, root: empty) { step in
                if step.done == step.total { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            let made = try await task.value
            ExportFolder.discard([made])
            XCTFail("it was stopped")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let archive = try await ServerRestore.backup(of: copies, from: client, root: empty)
        ExportFolder.discard([archive])
    }

    // MARK: PDFs from a computer

    private func makeInbox() async throws -> (inbox: ServerInbox, center: ServerCenter, store: LibraryStore) {
        let schema = LibraryIndex.schema
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        containers.append(container)
        let store = LibraryStore(root: root, context: container.mainContext), center = try makeCenter(Shared<Data?>(nil))
        try await center.pair("notes.example.com", code: server.code)
        await center.sendNow()
        let inbox = ServerInbox(center: center, library: store, holding: temporaryRoot(self).url)
        addTeardownBlock { @MainActor in inbox.stop() }
        return (inbox, center, store)
    }

    private func pdf(pages: Int, password: String? = nil) -> Data {
        var info: [String: Any] = [:]
        if let password { info = [kCGPDFContextUserPassword as String: password, kCGPDFContextOwnerPassword as String: password] }
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = info
        return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: PageSize.letter.points), format: format).pdfData { context in
            for _ in 0..<pages { context.beginPage() }
        }
    }

    @discardableResult
    private func post(_ data: Data, _ name: String, to course: UUID? = nil) -> UUID {
        let parcel = ServerParcel(id: UUID(), name: name, courseID: course, blob: ServerBlob(of: data))
        server.add(parcel, data)
        return parcel.id
    }

    func testAPDFFromAComputerBecomesANotebookInItsCourse() async throws {
        let (inbox, _, store) = try await makeInbox()
        let course = FolderRecord(id: UUID())
        course.name = "Calculus"
        store.context.insert(course)
        store.saveIndex()
        let id = post(pdf(pages: 2), "Unit 3/4: review", to: course.id)
        inbox.start()
        await waitUntil { server.outcome(of: id) != nil }
        XCTAssertEqual(server.outcome(of: id), "")
        let record = try XCTUnwrap(store.record(id))
        XCTAssertEqual(record.title, "Unit 3/4: review")
        XCTAssertEqual(record.pageCount, 2)
        XCTAssertEqual(record.folder?.id, course.id)
        await waitUntil { inbox.arrival != nil }
        XCTAssertEqual(inbox.arrival?.notebook, id)
    }

    func testAPDFIsNotBroughtInTwice() async throws {
        let (inbox, _, store) = try await makeInbox()
        let id = post(pdf(pages: 1), "Worksheet"), parcel = server.parcels[0]
        inbox.start()
        await waitUntil { server.outcome(of: id) != nil }
        await waitUntil { inbox.arrival != nil }
        let arrival = inbox.arrival
        // As when the answer that it is in was lost on the way.
        server.finished = [:]
        server.parcels = [parcel]
        inbox.restart()
        await waitUntil { server.outcome(of: id) != nil }
        XCTAssertEqual(server.outcome(of: id), "")
        XCTAssertEqual(try store.context.fetchCount(FetchDescriptor<NotebookRecord>()), 1)
        XCTAssertEqual(inbox.arrival, arrival, "nothing new to tell of")
    }

    func testAPDFThatCannotComeInSaysWhyAndHoldsUpNoOther() async throws {
        let (inbox, _, store) = try await makeInbox()
        let locked = post(pdf(pages: 1, password: "owl"), "Locked"), damaged = post(Data("%PDF-1.7 and no more".utf8), "Damaged")
        let good = post(pdf(pages: 1), "Good", to: UUID())
        inbox.start()
        await waitUntil { [locked, damaged, good].allSatisfy { server.outcome(of: $0) != nil } }
        XCTAssertEqual([locked, damaged, good].map { server.outcome(of: $0) }, ["locked", "unreadable", ""])
        XCTAssertEqual(try store.context.fetch(FetchDescriptor<NotebookRecord>()).map(\.id), [good])
        XCTAssertNil(store.record(good)?.folder, "its course is gone, so it is in no course")
    }

    func testNothingIsAskedOfAServerThatIsLetGoOrTakesNoPDFs() async throws {
        let (inbox, center, _) = try await makeInbox()
        center.disconnect()
        server.asked = []
        inbox.start()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(server.asked.count, 0)

        // A server from before there was an inbox.
        try await center.pair("notes.example.com", code: server.code)
        await center.sendNow()
        server.asked = []
        server.hasInbox = false
        inbox.start()
        await waitUntil { server.timesAsked("/v1/inbox/take") > 0 }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(server.timesAsked("/v1/inbox/take"), 1)
    }

    func testSyncNowSavesSendsAndBringsInWhatWaitsWithoutAPause() async throws {
        let notebook = try await makeNotebook("Mechanics")
        let (inbox, center, store) = try await makeInbox()
        inbox.start()
        // With nothing there it is five seconds until the next time it asks.
        await waitUntil { server.timesAsked("/v1/inbox/take") > 0 }
        try await Task.sleep(for: .milliseconds(100))
        let id = post(pdf(pages: 1), "Worksheet")
        center.sendSoon()
        let syncNow = SyncNow(server: center, inbox: inbox) { (try? await self.edit(notebook.id, title: "Waves")) != nil }
        XCTAssertTrue(syncNow.isOffered)
        XCTAssertEqual(server.timesAskedAtOnce, 0)
        await syncNow.run()
        XCTAssertEqual(server.timesAskedAtOnce, 1)
        XCTAssertEqual(server.outcome(of: id), "")
        XCTAssertEqual(store.record(id)?.title, "Worksheet")
        XCTAssertEqual(inbox.arrival?.notebook, id)
        XCTAssertEqual(try server.view(notebook.id)["title"], .string("Waves"), "what was open was saved first")
        XCTAssertNil(syncNow.news, "the PDF has a slip of its own")
        XCTAssertFalse(syncNow.isBusy)
    }

    func testSyncNowDoesNotWaitOutAFailureAndSaysWhatCameOfIt() async throws {
        let (inbox, center, _) = try await makeInbox()
        let isOffline = Shared(true)
        server.before = { _ in if isOffline.value { throw URLError(.notConnectedToInternet) } }
        let syncNow = SyncNow(server: center, inbox: inbox) { true }
        await syncNow.run()
        XCTAssertEqual(syncNow.news?.message, ServerError.offline.localizedDescription)
        XCTAssertEqual(syncNow.news?.isTrouble, true)

        // By itself it would be half a minute until either is tried again.
        isOffline.value = false
        let id = post(pdf(pages: 1), "Worksheet")
        await syncNow.run()
        XCTAssertEqual(server.outcome(of: id), "")
        XCTAssertNil(center.lastError)
        await syncNow.run()
        XCTAssertEqual(syncNow.news?.message, String(localized: "Everything is up to date"))
        XCTAssertEqual(syncNow.news?.isTrouble, false)

        // It goes on asking by itself, until the server is let go.
        let asked = server.timesAsked("/v1/inbox/take")
        await waitUntil { server.timesAsked("/v1/inbox/take") > asked }
        center.disconnect()
        XCTAssertFalse(syncNow.isOffered)
        server.asked = []
        await syncNow.run()
        XCTAssertEqual(server.asked.count, 0)
    }

    func testAComputerCanAskForASyncAndIsToldWhatCameOfIt() async throws {
        let notebook = try await makeNotebook("Mechanics")
        let (inbox, center, _) = try await makeInbox()
        let isSaved = Shared(true), syncNow = SyncNow(server: center, inbox: inbox) {
            (try? await self.edit(notebook.id, title: "Waves")) != nil && isSaved.value
        }
        let wish = UUID(), id = post(pdf(pages: 1), "Worksheet")
        server.ask(wish)
        inbox.start()
        await waitUntil { server.answer(to: wish) != nil && server.outcome(of: id) != nil }
        XCTAssertEqual(server.answer(to: wish), "")
        XCTAssertEqual(try server.view(notebook.id)["title"], .string("Waves"))
        XCTAssertEqual(server.outcome(of: id), "", "a PDF that waits comes in as well")
        XCTAssertNil(syncNow.news, "only the computer is told")

        inbox.stop()
        isSaved.value = false
        let other = UUID()
        server.ask(other)
        inbox.start()
        await waitUntil { server.answer(to: other) != nil }
        XCTAssertEqual(server.answer(to: other), "unsaved")
    }

    func testSyncNowNeverSaysAllIsWellWhenItWasStoppedOrCouldNotSave() async throws {
        let (inbox, center, _) = try await makeInbox()
        // Set before anything asks, because the inbox goes on asking by itself.
        let isHolding = Shared(false), isHeld = Shared(false), isSaved = Shared(false)
        server.before = { _ in
            guard isHolding.value else { return }
            isHeld.value = true
            try await Task.sleep(for: .seconds(600))
        }
        let syncNow = SyncNow(server: center, inbox: inbox) { isSaved.value }
        let id = post(pdf(pages: 1), "Worksheet")
        await syncNow.run()
        let news = try XCTUnwrap(syncNow.news)
        XCTAssertTrue(news.isTrouble)
        XCTAssertEqual(news.notebook, id, "the PDF that came in can still be opened")
        XCTAssertTrue(news.message.contains("Worksheet"))

        // Let go while it waits for the server.
        isSaved.value = true
        inbox.stop()
        center.onPairingChanged = { inbox.restart() }
        isHolding.value = true
        let run = Task { await syncNow.run() }
        await waitUntil { isHeld.value && center.isSending }
        center.disconnect()
        await run.value
        XCTAssertEqual(syncNow.news, news, "nothing new was said")
        XCTAssertFalse(syncNow.isBusy)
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

    func testTooManyCodesSayHowLongToWait() async throws {
        let center = try makeCenter(Shared<Data?>(nil))
        for (status, wait, expected) in [(429, 590, .tooManyCodes(minutes: 10)), (429, 5, .tooManyCodes(minutes: 1)), (429, nil, .tooBusy),
                                         (429, Int.max, .tooManyCodes(minutes: 60)),
                                         // The Worker's own answer when the server is down. No code was tried.
                                         (503, 30, .tooBusy)] as [(Int, Int?, ServerError)] {
            server.refusal = status
            server.retryAfter = wait
            let error = await failure { try await center.pair("notes.example.com", code: "ABCD-2345") }
            XCTAssertEqual(error, expected)
        }
        XCTAssertNil(center.pairing)
    }

    func testLeavingTheAppWaitsForThePassUnderWay() async throws {
        _ = try await makeNotebook("Mechanics")
        let center = try makeCenter(Shared<Data?>(nil))
        try await center.pair("notes.example.com", code: server.code)
        server.before = { _ in throw URLError(.notConnectedToInternet) }
        await center.sendNow()
        XCTAssertNotNil(center.lastError)

        // Asked for while a failure is waited out, with everything here saved.
        let isLetThrough = Shared(false)
        server.before = { _ in while !isLetThrough.value { try await Task.sleep(for: .milliseconds(5)) } }
        let asked = Task { await center.sendNow() }
        while !center.isSending { await Task.yield() }
        XCTAssertTrue(center.hasWaiting)
        let leaving = Task {
            await center.sendNow(asked: false)
            return center.isSending
        }
        for _ in 0..<20 { await Task.yield() }
        isLetThrough.value = true
        let isStillSending = await leaving.value
        XCTAssertFalse(isStillSending)
        await asked.value
        XCTAssertNil(center.lastError)
        center.disconnect()
        XCTAssertFalse(center.hasWaiting)
    }

    func testARestoreStoppedBeforeItsFirstFileAddsNothing() async throws {
        _ = try await makeNotebook("Mechanics")
        let center = try makeCenter(Shared<Data?>(nil)), wasAdded = Shared(false)
        center.takeBackup = { _ in
            wasAdded.value = true
            throw ServerError.damaged
        }
        try await center.pair("notes.example.com", code: server.code)
        await center.sendNow()
        let copies = try await center.look()
        server.asked = []
        // Cancel comes while the restore waits for a pass to end.
        server.before = { _ in
            while await center.restoring == nil { await Task.yield() }
            await center.stopRestoring()
        }
        let sending = Task { await center.sendNow() }
        while !center.isSending { await Task.yield() }
        do {
            _ = try await center.restore(copies)
            XCTFail("it was stopped")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        await sending.value
        XCTAssertFalse(wasAdded.value)
        XCTAssertNil(center.restoring)
        XCTAssertFalse(server.asked.contains { $0.method == "GET" && $0.path.hasPrefix("/v1/blobs/") })
        server.before = { _ in }
        center.disconnect()
    }

    func testAFailureWaitsLongerEachTime() {
        XCTAssertEqual((1...7).map { ServerCenter.backoff(after: $0) }, [30, 60, 120, 240, 480, 900, 900].map { Duration.seconds($0) })
        XCTAssertEqual(ServerCenter.backoff(after: 100), .seconds(900))
        XCTAssertEqual(ServerCenter.backoff(after: 1, asked: 120), .seconds(120))
        XCTAssertEqual(ServerCenter.backoff(after: 3, asked: 5), .seconds(120))
    }
}
