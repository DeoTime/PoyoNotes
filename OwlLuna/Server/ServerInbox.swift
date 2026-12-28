import Foundation
import Observation
import SwiftUI
import os

/// A PDF that a computer sent, waiting on the server for a device to make a notebook of it. The notebook takes its ID, so that it
/// never comes in twice.
struct ServerParcel: Equatable, Sendable {
    /// Why it can't come in, as the computer is told.
    enum Problem: String, Sendable {
        case locked, unreadable, empty

        init(_ error: ImportError) {
            self = switch error {
            case .locked: .locked
            case .empty: .empty
            case .unreadable, .invalidPDF: .unreadable
            }
        }
    }

    var id: UUID
    var name: String
    /// The course it was sent to, or a unit in one.
    var courseID: UUID?
    var blob: ServerBlob
}

/// Brings in the PDFs that a computer sent through the user's own server, while the app is in front. Each becomes a notebook.
@MainActor
@Observable
final class ServerInbox {
    /// What came in together, for the slip.
    struct Arrival: Equatable {
        let id = UUID()
        /// Nil when several came.
        var notebook: UUID?
        var message: String
    }

    private(set) var arrival: Arrival?

    /// Sync Now was pressed on a computer: saves and sends, and says why not all of it went.
    @ObservationIgnored var onAsked: (@MainActor () async -> ServerClient.SyncProblem?)?

    @ObservationIgnored private let center: ServerCenter
    @ObservationIgnored private let library: LibraryStore
    /// Where a PDF is while it is fetched. One that was cut off carries on from what is there.
    @ObservationIgnored private let holding: URL
    @ObservationIgnored private let log = Logger(category: "server")
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var isOn = false

    init(center: ServerCenter, library: LibraryStore, holding: URL = IncomingPDFs.holding) {
        self.center = center
        self.library = library
        self.holding = holding
    }

    /// Asks for what waits, and goes on asking until it is stopped or there is no server to ask.
    func start() {
        guard !isOn, center.inboxClient != nil else { return }
        isOn = true
        // The last one may still be bringing a PDF in.
        let last = loop
        loop = Task { [weak self] in
            await last?.value
            await self?.run()
        }
    }

    /// Not while the app is away, for one.
    var isAsking: Bool { isOn }

    func stop() {
        isOn = false
        loop?.cancel()
    }

    func restart() {
        stop()
        start()
    }

    /// Asks at once, without waiting out a failure or for a PDF still to be sent, and returns when what waited is in.
    /// Then it goes on asking as before.
    func checkNow() async throws {
        guard center.inboxClient != nil else { return }
        stop()
        isOn = true
        // One that was coming in is taken up again from what is here.
        let last = loop
        let check = Task { [weak self] in
            await last?.value
            try await self?.checkOnce()
        }
        loop = Task { [weak self] in
            await withTaskCancellationHandler { _ = await check.result } onCancel: { check.cancel() }
            await self?.run()
        }
        try await check.value
    }

    private func checkOnce() async throws {
        guard let client = center.inboxClient else { return }
        do {
            try await bringIn(client.takeWaiting(wait: 0).parcels, from: client)
        } catch ServerError.notFound {
            // An older server, which takes no PDFs.
        } catch where Task.isCancelled {
            throw CancellationError()
        }
    }

    private func run() async {
        var failures = 0
        while !Task.isCancelled, let client = center.inboxClient {
            let asked = ContinuousClock.now
            var isAnswered = false
            do {
                let (parcels, sync) = try await client.takeWaiting(sync: onAsked != nil)
                isAnswered = true
                // First, because somebody waits for it. A PDF can take a while.
                if let sync { try await answer(sync, to: client) }
                try await bringIn(parcels, from: client)
                failures = 0
                // A server that has nothing holds the answer back. One that didn't is stopping.
                if parcels.isEmpty, sync == nil, ContinuousClock.now - asked < .seconds(5) { try await Task.sleep(for: .seconds(5)) }
            } catch is CancellationError {
                break
            } catch ServerError.notPaired {
                // The next pass finds that out too, and Settings says it.
                center.schedule(after: .zero)
                break
            } catch ServerError.notFound {
                // An older server, which takes no PDFs.
                break
            } catch {
                failures += 1
                log.error("bringing PDFs in failed: \(error.localizedDescription)")
                // A server that can't be reached is soon asked again. A PDF that won't come in isn't, as it is fetched whole each time.
                let pause = ServerCenter.backoff(after: failures)
                try? await Task.sleep(for: isAnswered ? pause : min(pause, .seconds(60)))
            }
        }
        if !Task.isCancelled { isOn = false }
    }

    private func answer(_ id: UUID, to client: ServerClient) async throws {
        guard let onAsked else { return }
        let problem = await onAsked()
        // Said even when the app was left meanwhile, which stops the loop but not what it sends.
        try await Task { try await client.finishSync(id, problem: problem) }.value
    }

    /// One that fails doesn't hold up those after it, unless it is the server that failed.
    private func bringIn(_ parcels: [ServerParcel], from client: ServerClient) async throws {
        var arrived: [ServerParcel] = [], failure: (any Error)?
        defer { announce(arrived) }
        for parcel in parcels {
            // It may have been disconnected, or a restore begun, since they were asked for.
            guard center.inboxClient?.token == client.token else { throw CancellationError() }
            do {
                var problem: ServerParcel.Problem?
                if !isHere(parcel.id) {
                    problem = try await add(parcel, from: client)
                    if problem == nil { arrived.append(parcel) }
                }
                try await client.finish(parcel.id, problem: problem)
            } catch ServerError.notFound {
                // The computer took it back while it came in.
            } catch let error as ServerError where error != .damaged {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    /// Whether the notebook was made before and only the server wasn't told.
    private func isHere(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: library.root.package(id).path(percentEncoded: false))
    }

    /// Makes a notebook of a PDF, or says why it can't be one.
    private func add(_ parcel: ServerParcel, from client: ServerClient) async throws -> ServerParcel.Problem? {
        let folder = holding.appending(path: parcel.id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(parcel.blob.sha256).pdf")
        do {
            try await client.fetch(parcel.blob, to: file)
        } catch ServerError.notFound {
            // Taken back, or lost there. Asked for again at once it would only be missing again.
            throw ServerError.damaged
        }
        try Task.checkCancellation()
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try await library.importPDF(from: file, folder: library.folder(parcel.courseID), folderID: parcel.courseID, id: parcel.id, title: parcel.name)
            return nil
        } catch let error as ImportError {
            return ServerParcel.Problem(error)
        }
    }

    private func announce(_ arrived: [ServerParcel]) {
        guard let first = arrived.first else { return }
        let isOnly = arrived.count == 1
        let message = isOnly ? String(localized: "“\(first.name.orUntitled)” came in from your computer")
            : String(localized: "The PDFs from your computer are in your library")
        AccessibilityNotification.Announcement(message).post()
        arrival = Arrival(notebook: isOnly ? first.id : nil, message: message)
    }
}
