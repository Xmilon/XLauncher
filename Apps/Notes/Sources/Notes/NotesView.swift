import SwiftUI
import UserNotifications

struct NotesView: View {
    private let store = NoteStore()
    @State private var notes = NoteStore().load()
    @State private var path: [UUID] = []
    @State private var saveFailed = false
    @State private var notificationsOff = false

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationTitle("Notes")
                .navigationDestination(for: UUID.self) { id in
                    TextEditor(text: text(of: id))
                        .padding(.horizontal)
                        .navigationBarTitleDisplayMode(.inline)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Test notification", systemImage: "bell", action: testNotification)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("New note", systemImage: "square.and.pencil", action: addNote)
                    }
                }
        }
        .onChange(of: path) { if path.isEmpty { notes.removeAll(where: \.isBlank) } }
        .onChange(of: notes) { do { try store.save(notes) } catch { saveFailed = true } }
        .tint(.orange)
        .alert("Could not save your notes", isPresented: $saveFailed) {}
        .alert("Notifications are off for Notes", isPresented: $notificationsOff) {}
    }

    private var list: some View {
        List {
            ForEach(notes) { note in
                NavigationLink(value: note.id) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(note.title).font(.headline)
                        Text(note.preview).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .padding(.vertical, 4)
                }
            }
            .onDelete { notes.remove(atOffsets: $0) }
        }
        .overlay { if notes.isEmpty { ContentUnavailableView("No notes", systemImage: "note.text") } }
    }

    /// A notification in 5 seconds, to try notifications: go to the Home Screen and wait.
    private func testNotification() {
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { notificationsOff = true; return }
            let content = UNMutableNotificationContent()
            content.title = "Test"
            content.body = notes.first { !$0.isBlank }?.title ?? "No notes yet"
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "test", content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)))
        }
    }

    private func addNote() {
        let note = Note()
        notes.insert(note, at: 0)
        path = [note.id]
    }

    private func text(of id: UUID) -> Binding<String> {
        Binding(
            get: { notes.first { $0.id == id }?.text ?? "" },
            set: { new in if let i = notes.firstIndex(where: { $0.id == id }) { notes[i].text = new } }
        )
    }
}
