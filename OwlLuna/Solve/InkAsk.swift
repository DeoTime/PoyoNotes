import SwiftUI

/// One question to OpenAI at a time, and what became of it. Nothing is asked again by itself, because an answer that was lost may still
/// have been charged for.
@MainActor
@Observable
final class InkAsk {
    enum Phase: Equatable { case idle, needsKey, working, failed }

    private(set) var phase = Phase.idle {
        // The screen going dark would cut the answer off, though it would still be paid for.
        didSet { IdleTimer.shared.hold(phase == .working, by: self) }
    }
    private(set) var failure: SolveError?

    @ObservationIgnored private let client: @MainActor () -> SolveClient?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The question that failed or is waiting for a key.
    @ObservationIgnored private var again: (@MainActor () -> Void)?

    init(client: @escaping @MainActor () -> SolveClient? = { SolveKey.shared.value.map { SolveClient(key: $0) } }) {
        self.client = client
    }

    func ask<Reply: Sendable>(_ question: @escaping @MainActor (SolveClient) async throws -> Reply, done: @escaping @MainActor (Reply) -> Void) {
        guard phase != .working else { return }
        again = { [weak self] in self?.ask(question, done: done) }
        failure = nil
        guard let client = client() else { return phase = .needsKey }
        phase = .working
        // Time to finish if the app is left for a moment. iPadOS gives about half a minute.
        task = UIApplication.shared.withBackgroundTime("Solve") { [weak self] in
            do {
                let reply = try await question(client)
                guard !Task.isCancelled, let self else { return }
                self.again = nil
                self.phase = .idle
                done(reply)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError), let self else { return }
                self.failure = error as? SolveError ?? .badReply
                self.phase = .failed
            }
        }
    }

    func tryAgain() { again?() }

    func cancel() {
        task?.cancel()
        if phase == .working { phase = .idle }
    }
}

/// What a sheet shows while its question is out: a prompt for the key, the wait, or what went wrong. Its own content otherwise.
struct InkAskStage<Content: View>: View {
    let ask: InkAsk
    let waiting: LocalizedStringKey
    let failed: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        Group {
            switch ask.phase {
            case .idle: content
            case .needsKey: keyNeeded
            case .working:
                ProgressView { Text(waiting).foregroundStyle(Color.ink) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("solve.waiting")
            case .failed: failure
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // It may be added in Settings in another window.
        .onChange(of: SolveKey.shared.value) { _, key in if key != nil, ask.phase == .needsKey { ask.tryAgain() } }
    }

    private var keyNeeded: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.x4) {
                Text("Add your OpenAI key").displayFont(22, relativeTo: .title2).foregroundStyle(Color.ink)
                Text("This uses your own OpenAI account, and each use costs a little. The ink you circled is sent to OpenAI.")
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                SolveKeyField { ask.tryAgain() }
            }
            .padding(Space.x5)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var failure: some View {
        ScrollView {
            VStack(spacing: Space.x4) {
                EmptyPlate(failed, systemImage: "exclamationmark.triangle", message: Text(ask.failure?.message ?? ""))
                if ask.failure == .wrongKey { SolveKeyField { ask.tryAgain() } }
                Button("Try Again") { ask.tryAgain() }
                    .buttonStyle(.owlLuna(.primary))
                    .accessibilityIdentifier("solve.again")
            }
            .padding(Space.x4)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
