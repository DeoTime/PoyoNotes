import SwiftUI
import SwiftData

/// A course's wrong questions on its page: how many there are, how many are due, and the way into the book.
struct CourseWrongQuestions: View {
    let courseID: UUID
    @Environment(FlashcardLibrary.self) private var library
    @Environment(AppModel.self) private var app: AppModel?
    @Query private var records: [NotebookRecord]
    @Query private var folders: [FolderRecord]
    @State private var isOpen = false

    var body: some View {
        let tree = FolderTree(folders: folders), course = tree.course(of: courseID) ?? courseID
        let courses = WrongFilter.courses(of: records, tree: tree), today = ActivityFile.dayKey(for: .now, calendar: .current)
        let questions = WrongFilter.cards(WrongFilter.questions(in: library, records: records), course: .course(course)) { courses[$0] }
        let due = questions.filter { $0.card.isDue(on: today) }.count
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(spacing: Space.x4) {
                WrongBookMark()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wrong Questions").eyebrowStyle(Color.accentColor)
                    if questions.isEmpty {
                        Text(WrongBook.howTo).font(.subheadline).foregroundStyle(Color.textSecondary)
                    } else {
                        Text("\(questions.count) wrong questions").displayFont(21, relativeTo: .title3).foregroundStyle(Color.ink)
                        Text(due > 0 ? String(localized: "\(due) due today") : String(localized: "None due today"))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(Color.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("course.wrong.summary")
            if !questions.isEmpty {
                Button { isOpen = true } label: { Label("Open Wrong Questions", systemImage: "book.closed") }
                    .buttonStyle(.owlLuna)
                    .accessibilityIdentifier("course.wrong.open")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The window's own way of opening a notebook, which asks for a locked one first.
        .wrongBook(isPresented: $isOpen, course: .course(course)) { app?.pendingAction = .open($0, page: $1) }
    }
}
