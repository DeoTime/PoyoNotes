import Foundation
import Observation
import PencilKit
import UIKit

/// Takes circled ink from handwriting to a checked answer, stopping in between for the reading to be put right.
@MainActor
@Observable
final class SolveModel {
    enum Phase: Equatable { case needsKey, reading, confirming, solving, solved, failed }

    private(set) var phase = Phase.needsKey {
        // The screen going dark would cut the answer off, though it would still be paid for.
        didSet { IdleTimer.shared.hold(phase == .reading || phase == .solving, by: self) }
    }
    private(set) var failure: SolveError?
    /// The last answer. It is kept while its problem is looked at again, so that going back to it costs nothing.
    private(set) var solved: SolvedProblem?
    /// How many hints are shown in place of the answer. Nil once the answer may be seen.
    private(set) var hintsShown: Int?
    /// The problem as it was read, and then as it was put right.
    var problem = ""

    @ObservationIgnored private let ink: [PKDrawing]
    /// Sent instead of the ink where what was circled is printed.
    @ObservationIgnored private let picture: Data?
    @ObservationIgnored private let client: @MainActor () -> SolveClient?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What to do again after it failed.
    @ObservationIgnored private var last = Phase.reading
    @ObservationIgnored private var hinting = false

    init(ink: [PKDrawing], picture: Data? = nil, client: @escaping @MainActor () -> SolveClient? = { SolveKey.shared.value.map { SolveClient(key: $0) } }) {
        self.ink = ink
        self.picture = picture
        self.client = client
    }

    var canSolve: Bool { !SolveAnswer.clean(problem).isEmpty }
    /// Whether closing now would throw away something that was paid for.
    var holdsWork: Bool { phase == .solving || solved != nil || canSolve }
    var canGoBack: Bool { phase == .confirming && solved?.problem == SolveAnswer.clean(problem) }

    func goBack() {
        if canGoBack { phase = .solved }
    }

    func read() {
        guard phase != .reading, phase != .solving else { return }
        guard let client = client() else { return phase = .needsKey }
        let ink = ink, picture = picture
        run(.reading) { model in
            let pictures: [Data] = if let picture { [picture] } else { await SolveInk.pictures(of: ink) }
            let latex = try await client.read(pictures)
            try Task.checkCancellation()
            model.problem = latex
            model.phase = .confirming
        }
    }

    /// Hints come with every answer, so asking for them first is the same one request. `hinting` only keeps the answer back.
    func solve(hinting: Bool = false) {
        let asked = SolveAnswer.clean(problem)
        guard phase != .reading, phase != .solving, !asked.isEmpty else { return }
        last = .solving
        self.hinting = hinting
        guard let client = client() else { return phase = .needsKey }
        run(.solving) { model in
            let found = try await client.solve(asked)
            let check = await SolveChecker.shared.check(asked, found.answer)
            let units = await SolveChecker.shared.units(asked, found.answer)
            try Task.checkCancellation()
            let hints = found.hints.filter { !found.answer.isGiven(by: $0) }
            model.solved = SolvedProblem(problem: asked, answer: found.answer, steps: found.steps, check: check, hints: hints, units: units)
            model.hintsShown = hinting ? min(hints.count, 1) : nil
            model.phase = .solved
        }
    }

    func nextHint() {
        if let shown = hintsShown, let solved { hintsShown = min(shown + 1, solved.hints.count) }
    }

    func showAnswer() { hintsShown = nil }

    func editProblem() {
        guard phase == .solved || phase == .failed else { return }
        failure = nil
        phase = .confirming
    }

    func tryAgain() {
        if last == .solving { solve(hinting: hinting) } else { read() }
    }

    func cancel() {
        task?.cancel()
        if phase == .reading || phase == .solving { phase = canSolve ? .confirming : .needsKey }
    }

    private func run(_ phase: Phase, _ work: @escaping @MainActor (SolveModel) async throws -> Void) {
        task?.cancel()
        last = phase
        failure = nil
        self.phase = phase
        // Time to finish if the app is left for a moment. iPadOS gives about half a minute.
        task = UIApplication.shared.withBackgroundTime("Solve") { [weak self] in
            do {
                guard let self else { return }
                try await work(self)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let self else { return }
                self.failure = error as? SolveError ?? .badReply
                self.phase = .failed
            }
        }
    }
}
