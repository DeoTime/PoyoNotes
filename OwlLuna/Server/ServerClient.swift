import CryptoKit
import Foundation

enum ServerError: LocalizedError, Equatable {
    case badAddress, badCode, notPaired, offline, untrusted, timedOut, redirected, full, tooOld, damaged, noRoom, badReply, notFound
    /// `limited` is the server's own word that there were too many requests, `busy` that it or what is in front of it can't answer now.
    case busy(retryAfter: Int?), limited(retryAfter: Int?), rejected(Int), server(Int)
    /// Said of a pairing, which nothing tries again.
    case tooManyCodes(minutes: Int), tooBusy
    /// The server has a newer revision than the one that was to be replaced, sent by `device`.
    case conflict(rev: Int, device: ServerDevice?)
    /// A commit named files the server doesn't have.
    case missingBlobs([String])
    /// The server has this much of a file, not what was assumed.
    case offset(Int)

    var errorDescription: String? {
        switch self {
        case .badAddress: String(localized: "That address can't be used. It has to be a full web address that starts with “https://”.")
        case .badCode: String(localized: "The server didn't accept that code. Codes work once and for a few minutes, so make a new one and try again.")
        case .notPaired: String(localized: "The server no longer knows this device. Connect it again with a new code. Nothing here was changed.")
        case .offline: String(localized: "The server couldn't be reached. Check the internet connection and that the server is running.")
        case .untrusted: String(localized: "A safe connection to the server couldn't be made. It needs a certificate this device trusts.")
        case .timedOut: String(localized: "The server took too long to answer.")
        case .redirected: String(localized: "That address points to another one. Use the server's own address.")
        case .full: String(localized: "The server is out of space. Free some up there, then try again.")
        case .tooOld: String(localized: "The server and this app don't speak the same version. Update the older one.")
        case .damaged: String(localized: "A file didn't arrive as it was sent, so it wasn't used. Try again.")
        case .noRoom: String(localized: "There isn't enough free space on this device. Free some up, then try again.")
        case .badReply, .missingBlobs, .offset: String(localized: "The server's answer made no sense. Check the address, or update the server.")
        case .notFound: String(localized: "The server doesn't have that any more.")
        case .busy, .limited: String(localized: "The server is busy. It will be tried again in a moment.")
        case .tooManyCodes(let minutes):
            minutes == 1 ? String(localized: "Too many codes were tried. Wait a minute, then make a new code and try again.")
                : String(localized: "Too many codes were tried. Wait \(minutes) minutes, then make a new code and try again.")
        case .tooBusy: String(localized: "The server is busy. Try again in a moment.")
        case .conflict: String(localized: "Another device changed this on the server.")
        case .rejected(let status): String(localized: "The server turned the request down (\(status)).")
        case .server(let status): String(localized: "The server had a problem (\(status)).")
        }
    }
}

struct ServerDevice: Codable, Hashable, Sendable {
    var id: String
    var name: String
}

/// A file as the server knows it: by what is in it.
struct ServerBlob: Codable, Hashable, Sendable {
    var sha256: String
    var size: Int

    init(sha256: String, size: Int) {
        self.sha256 = sha256
        self.size = size
    }

    init(of data: Data) {
        self.init(sha256: SHA256.hash(data: data).hex, size: data.count)
    }

    /// Read a piece at a time, so a long recording is never in memory whole.
    init(of file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256(), size = 0
        while true {
            let count = try autoreleasepool { () -> Int in
                guard let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty else { return 0 }
                hash.update(data: piece)
                return piece.count
            }
            if count == 0 { break }
            size += count
        }
        self.init(sha256: hash.finalize().hex, size: size)
    }

    /// Nil for anything that doesn't name a file: a hash is also a file name here, so only hex is taken.
    init?(json: JSONValue?) {
        guard let sha256 = json?["sha256"]?.stringValue, sha256.count == 64, sha256.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let size = json?["size"]?.intValue, size >= 0 else { return nil }
        self.init(sha256: sha256.lowercased(), size: size)
    }

    var json: JSONValue { .object(["sha256": .string(sha256), "size": .number(Double(size))]) }
}

/// Speaks version 1 of the protocol with the user's own server. Everything goes through `send`, which a test stands in for.
struct ServerClient: Sendable {
    static let version = 1
    /// The largest piece a file is sent or fetched in.
    static let largestChunk = 4 << 20

    let base: URL
    let token: String?
    var send: SolveClient.Send = ServerClient.overHTTPS

    static let overHTTPS: SolveClient.Send = { try await ServerClient.session.data(for: $0) }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        // One piece of a file on a slow line.
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration, delegate: SolveClient.StaysPut(), delegateQueue: nil)
    }()

    /// The address as it was typed, or nil when nothing safe can be made of it. The token would cross the network in the open over plain HTTP.
    static func address(_ typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        return parts.url
    }

    /// The code as the server shows it, however it was typed.
    static func code(_ typed: String) -> String {
        let letters = typed.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return letters.count == 8 ? "\(letters.prefix(4))-\(letters.suffix(4))" : letters
    }

    // MARK: Asking

    private func request(_ method: String, _ path: String, _ query: [String: String] = [:], body: Data? = nil, type: String = "application/json") -> URLRequest {
        var url = base.appending(path: "v1/\(path)")
        if !query.isEmpty { url.append(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func bytes(_ request: URLRequest) async throws -> Data {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await send(request)
        } catch let error as URLError {
            throw Self.explained(error)
        }
        guard let answer = response as? HTTPURLResponse else { throw ServerError.badReply }
        guard (200..<300).contains(answer.statusCode) else { throw Self.failure(answer, data) }
        return data
    }

    private func ask<Reply: Decodable>(_ request: URLRequest, for reply: Reply.Type = Reply.self) async throws -> Reply {
        let data = try await bytes(request)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw ServerError.badReply }
        return reply
    }

    private static func explained(_ error: URLError) -> any Error {
        switch error.code {
        case .cancelled: CancellationError()
        case .timedOut: ServerError.timedOut
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .appTransportSecurityRequiresSecureConnection: ServerError.untrusted
        default: ServerError.offline
        }
    }

    private static func failure(_ answer: HTTPURLResponse, _ data: Data) -> ServerError {
        let json = try? JSONValue.parse(data)
        switch answer.statusCode {
        case 300..<400: return .redirected
        case 401: return .notPaired
        case 404, 410: return .notFound
        case 409:
            if let offset = json?["offset"]?.intValue { return .offset(offset) }
            guard let missing = json?["missing"]?.arrayValue else { return .rejected(409) }
            return .missingBlobs(missing.compactMap { $0.stringValue ?? $0["sha256"]?.stringValue })
        case 412:
            guard let rev = json?["rev"]?.intValue else { return .badReply }
            let device = json?["device"]
            return .conflict(rev: rev, device: device?["id"]?.stringValue.map { ServerDevice(id: $0, name: device?["name"]?.stringValue ?? "") })
        case 426: return .tooOld
        case 429: return .limited(retryAfter: answer.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) })
        case 503: return .busy(retryAfter: answer.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) })
        case 507: return .full
        case 400..<500: return .rejected(answer.statusCode)
        default: return .server(answer.statusCode)
        }
    }

    // MARK: Pairing

    struct Paired: Decodable, Sendable {
        var token: String
        var server: ServerDevice
    }

    struct Hello: Decodable, Sendable {
        var version: Int
        var server: ServerDevice
        /// The last revision it has given.
        var rev: Int
        var chunk: Int?

        private enum CodingKeys: String, CodingKey {
            case version = "protocol", server, rev, chunk
        }
    }

    func pair(code: String, device: ServerDevice) async throws -> Paired {
        let body = JSONValue.object(["code": .string(Self.code(code)), "device": .object(["id": .string(device.id), "name": .string(device.name)])])
        do {
            let paired: Paired = try await ask(request("POST", "pair", body: body.serialized(pretty: false)))
            // It goes in a header, where a line break would start another one.
            guard !paired.token.isEmpty, paired.token.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }) else { throw ServerError.badReply }
            return paired
        } catch ServerError.notPaired {
            throw ServerError.badCode
        } catch ServerError.rejected(let status) where [400, 403, 422].contains(status) {
            throw ServerError.badCode
        } catch ServerError.limited(let seconds?) {
            throw ServerError.tooManyCodes(minutes: max((min(seconds, 3600) + 59) / 60, 1))
        } catch ServerError.limited, ServerError.busy {
            throw ServerError.tooBusy
        } catch ServerError.notFound {
            throw ServerError.badReply
        }
    }

    func hello() async throws -> Hello {
        let hello: Hello = try await ask(request("GET", "hello"))
        guard hello.version == Self.version else { throw ServerError.tooOld }
        return hello
    }

    private struct Installable: Decodable { var app: SignedApp? }

    /// The app as the server has it signed, to install on this iPad. Nil when it has none, or is from before it could.
    func signedApp() async throws -> SignedApp? {
        do {
            let reply: Installable = try await ask(request("GET", "install"))
            return reply.app
        } catch ServerError.notFound {
            return nil
        }
    }

    // MARK: Files

    private struct Missing: Decodable {
        struct Blob: Decodable {
            var sha256: String
            var offset: Int?
        }
        var missing: [Blob]
    }

    private struct Stored: Decodable {
        var offset: Int?
        var done: Bool
    }

    /// Which of these the server lacks, and how much of each it already has.
    func missing(_ blobs: [ServerBlob]) async throws -> [String: Int] {
        var result: [String: Int] = [:]
        for start in stride(from: 0, to: blobs.count, by: 500) {
            let body = JSONValue.object(["blobs": .array(blobs[start..<min(start + 500, blobs.count)].map(\.json))])
            let reply: Missing = try await ask(request("POST", "blobs/missing", body: body.serialized(pretty: false)))
            for blob in reply.missing { result[blob.sha256] = blob.offset ?? 0 }
        }
        return result
    }

    /// Sends a file in pieces from where the server has got to, which a cut-off one carries on from. `allowed` is asked before each piece.
    func put(_ file: URL, as blob: ServerBlob, from start: Int = 0, chunk: Int = ServerClient.largestChunk, allowed: @Sendable () async throws -> Void) async throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset = (0...blob.size).contains(start) ? start : 0
        var corrections = 0, restarts = 0
        while true {
            try await allowed()
            try handle.seek(toOffset: UInt64(offset))
            let wanted = min(chunk, blob.size - offset)
            let piece = try wanted > 0 ? handle.read(upToCount: wanted) ?? Data() : Data()
            guard piece.count == wanted else { throw ServerError.damaged }
            do {
                let stored: Stored = try await ask(request("PUT", "blobs/\(blob.sha256)", ["offset": "\(offset)", "size": "\(blob.size)"],
                                                           body: piece, type: "application/octet-stream"))
                if stored.done { return }
                let next = stored.offset ?? offset + wanted
                guard next > offset, next <= blob.size else { throw ServerError.badReply }
                offset = next
            } catch ServerError.offset(let there) {
                corrections += 1
                guard corrections <= 5, (0...blob.size).contains(there) else { throw ServerError.badReply }
                offset = there
            } catch ServerError.rejected(422) {
                restarts += 1
                guard restarts <= 2 else { throw ServerError.damaged }
                offset = 0
            }
        }
    }

    /// Fetches a file into `file`, carrying on from what is there of it. One that isn't what was asked for is thrown away.
    func fetch(_ blob: ServerBlob, to file: URL, chunk: Int = ServerClient.largestChunk) async throws {
        if !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { try Data().write(to: file) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var offset = try Int(handle.seekToEnd())
        if offset > blob.size {
            try handle.truncate(atOffset: 0)
            offset = 0
        }
        while offset < blob.size {
            try Task.checkCancellation()
            let end = min(offset + chunk, blob.size)
            var ranged = request("GET", "blobs/\(blob.sha256)")
            ranged.setValue("bytes=\(offset)-\(end - 1)", forHTTPHeaderField: "Range")
            let piece = try await bytes(ranged)
            // A server that doesn't do ranges sends the whole file.
            if piece.count == blob.size, offset > 0 {
                try handle.truncate(atOffset: 0)
                offset = 0
            } else if piece.count != end - offset, piece.count != blob.size {
                throw ServerError.badReply
            }
            try handle.write(contentsOf: piece)
            offset += piece.count
        }
        guard try ServerBlob(of: file) == blob else {
            try? FileManager.default.removeItem(at: file)
            throw ServerError.damaged
        }
    }

    // MARK: PDFs from a computer

    /// Why not all of the notes went when a computer asked for them, as it is told.
    enum SyncProblem: String, Sendable { case unsaved, failed, busy, look }

    private struct Parcels: Decodable {
        struct File: Decodable {
            var id: UUID
            var name: String
            var courseID: UUID?
            var sha256: String
            var size: Int
        }
        var files: [File]
        var sync: UUID?
    }

    /// The PDFs waiting for a device, which are this one's to bring in from then on. With none there the server answers when one comes,
    /// or after `wait` seconds. With `sync` it also says when a computer wants the notes at once, by the ID of what it asked.
    func takeWaiting(wait: Int = 25, sync: Bool = false) async throws -> (parcels: [ServerParcel], sync: UUID?) {
        var query = ["wait": "\(wait)"]
        if sync { query["sync"] = "1" }
        let reply: Parcels = try await ask(request("POST", "inbox/take", query, body: Data("{}".utf8)))
        let parcels = try reply.files.map { file in
            let named = JSONValue.object(["sha256": .string(file.sha256), "size": .number(Double(file.size))])
            guard let blob = ServerBlob(json: named) else { throw ServerError.badReply }
            return ServerParcel(id: file.id, name: file.name, courseID: file.courseID, blob: blob)
        }
        return (parcels, reply.sync)
    }

    /// Says that what a computer asked for has been sent, or why not all of it was.
    func finishSync(_ id: UUID, problem: SyncProblem?) async throws {
        let body = JSONValue.object(problem.map { ["problem": .string($0.rawValue)] } ?? [:])
        _ = try await bytes(request("POST", "sync/\(id.uuidString.lowercased())/done", body: body.serialized(pretty: false)))
    }

    /// Says that a PDF is in, or why it can't be.
    func finish(_ id: UUID, problem: ServerParcel.Problem?) async throws {
        let body = JSONValue.object(problem.map { ["problem": .string($0.rawValue)] } ?? [:])
        _ = try await bytes(request("POST", "inbox/\(id.uuidString.lowercased())/done", body: body.serialized(pretty: false)))
    }

    // MARK: Notebooks

    /// The two halves of a notebook on the server: what is read on a computer, and the files it can be brought back from.
    enum Part: String, Sendable { case view, backup }

    private struct Revision: Decodable { var rev: Int }

    struct Changes: Decodable, Sendable {
        struct Notebook: Decodable, Sendable {
            var id: UUID
            var viewRev: Int?
            var backupRev: Int?
            var deleted: Bool?

            var rev: Int? { [viewRev, backupRev].compactMap { $0 }.max() }
        }
        var notebooks: [Notebook]
        var libraryRev: Int?

        /// The server writes 0 for what it doesn't have.
        fileprivate func withoutZeros() -> Changes {
            var result = self
            if libraryRev == 0 { result.libraryRev = nil }
            for index in notebooks.indices {
                if notebooks[index].viewRev == 0 { result.notebooks[index].viewRev = nil }
                if notebooks[index].backupRev == 0 { result.notebooks[index].backupRev = nil }
            }
            return result
        }
    }

    private func path(_ id: UUID) -> String { "notebooks/\(id.uuidString.lowercased())" }

    /// Says which revision a request replaces, so another device's work is never written over unseen.
    private func over(_ rev: Int?, _ request: URLRequest) -> URLRequest {
        var request = request
        if let rev { request.setValue("\"\(rev)\"", forHTTPHeaderField: "If-Match") } else { request.setValue("*", forHTTPHeaderField: "If-None-Match") }
        return request
    }

    func commit(_ body: Data, _ part: Part, of id: UUID, over rev: Int?) async throws -> Int {
        try await ask(over(rev, request("PUT", "\(path(id))/\(part.rawValue)", body: body)), for: Revision.self).rev
    }

    /// The server keeps what it had for a while.
    func delete(_ id: UUID, over rev: Int) async throws -> Int {
        try await ask(over(rev, request("DELETE", path(id))), for: Revision.self).rev
    }

    /// Erases every revision now, and whatever the server was sent and has in no list yet. Without a `rev` it takes whatever there is.
    func purge(_ id: UUID, over rev: Int?) async throws -> Int {
        let erasing = request("DELETE", path(id), ["purge": "1"])
        return try await ask(rev == nil ? erasing : over(rev, erasing), for: Revision.self).rev
    }

    func commitLibrary(_ body: Data, over rev: Int?) async throws -> Int {
        try await ask(over(rev, request("PUT", "library", body: body)), for: Revision.self).rev
    }

    func changes(since rev: Int = 0) async throws -> Changes {
        try await ask(request("GET", "changes", ["since": "\(rev)"]), for: Changes.self).withoutZeros()
    }

    func document(_ part: Part, of id: UUID) async throws -> JSONValue { try await ask(request("GET", "\(path(id))/\(part.rawValue)")) }

    func library() async throws -> JSONValue { try await ask(request("GET", "library")) }
}
