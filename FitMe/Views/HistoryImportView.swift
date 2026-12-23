import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Import training history: pick a JSON file (or paste it), see what is in it, import.
struct HistoryImportView: View {
    @Environment(\.modelContext) private var context
    @State private var file: HistoryImport?
    @State private var source = ""
    @State private var error: String?
    @State private var report: HistoryImport.Report?
    @State private var picking = false
    @State private var replacing = false
    @State private var confirmReplace = false

    /// A file copied into the app's Documents folder (by Xcode or devicectl) is offered too.
    static let documentsName = "fitme-import.json"
    private static var documentsURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(documentsName)
    }

    var body: some View {
        Form {
            Section {
                Button { picking = true } label: { Label("Choose a file", systemImage: "doc") }
                Button { paste() } label: { Label("Paste from clipboard", systemImage: "doc.on.clipboard") }
                if let url = Self.documentsURL, FileManager.default.fileExists(atPath: url.path) {
                    Button { load(url: url, name: "\(Self.documentsName) in the app's files") } label: {
                        Label("Use \(Self.documentsName)", systemImage: "tray.and.arrow.down")
                    }
                }
            } footer: {
                Text("A fit.me history file (JSON): profile, body readings, schedule, goal, notes for the coach, past and planned sessions, routines. What you logged here stays; a session already here is skipped.").eyebrow()
            }
            .listRowBackground(Theme.Palette.card)

            if let error {
                Section { Text(error).foregroundStyle(Theme.Palette.danger) }
                    .listRowBackground(Theme.Palette.card)
            }

            if let file, report == nil {
                Section {
                    ForEach(preview(file), id: \.self) { Text($0) }
                    Toggle("Erase this iPhone's journal first", isOn: $replacing)
                    if replacing {
                        Text("Your current plan, goal, workouts, routines, body readings and coach notes are erased first.")
                            .font(Theme.Typography.dataSmall).foregroundStyle(Theme.Palette.danger)
                    }
                    Button(replacing ? "Erase and import" : "Import") {
                        if replacing { confirmReplace = true } else { run(file) }
                    }
                    .bold()
                } header: {
                    Text(source).overline()
                }
                .listRowBackground(Theme.Palette.card)
            }

            if let report {
                Section {
                    ForEach(report.lines, id: \.self) { Label($0, systemImage: "checkmark") }
                } header: {
                    Text("Imported").overline()
                }
                .listRowBackground(Theme.Palette.card)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.Palette.background)
        .navigationTitle("Import history")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Erase your journal and import?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Erase and import", role: .destructive) { if let file { run(file) } }
        } message: {
            Text("Deletes your plan, goal, workouts, routines, body readings, coach chat and coach notes from this iPhone, then imports the file. Apple Health is not touched. This can't be undone.")
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.json, .plainText]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                load(url: url, name: url.lastPathComponent)
            case .failure(let e):
                error = e.localizedDescription
            }
        }
    }

    private func paste() {
        guard let text = UIPasteboard.general.string else {
            error = "The clipboard has no text."
            return
        }
        parse(Data(text.utf8), name: "Clipboard")
    }

    private func load(url: URL, name: String) {
        do {
            parse(try Data(contentsOf: url), name: name)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func parse(_ data: Data, name: String) {
        report = nil
        do {
            file = try HistoryImport.decode(data)
            source = name
            error = nil
        } catch {
            file = nil
            self.error = "This isn't a history file fit.me can read."
        }
    }

    private func run(_ file: HistoryImport) {
        do {
            report = try Journal(context: context).importHistory(file, replacing: replacing)
            try context.save()
            error = nil
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func preview(_ f: HistoryImport) -> [String] {
        let sessions = f.sessions ?? []
        let planned = sessions.filter { $0.status == "planned" }.count
        let sets = sessions.flatMap { $0.entries ?? [] }.flatMap(\.sets).filter { $0.status == "done" }.count
        var l: [String] = []
        if let p = f.profile { l.append("Profile" + (p.name.map { " for \($0)" } ?? "")) }
        if let s = f.schedule { l.append("Schedule: \(s.gymDays.count) gym days" + ((s.sports ?? []).isEmpty ? "" : " + \(s.sports!.map(\.name).joined(separator: ", "))")) }
        if let g = f.goal { l.append("Goal: \(g.statement)") }
        l.append("\(sessions.count - planned) past sessions, \(sets) logged sets")
        if planned > 0 { l.append("\(planned) planned sessions") }
        if let b = f.body, !b.isEmpty { l.append(b.count == 1 ? "1 body reading" : "\(b.count) body readings") }
        if let m = f.memory, !m.isEmpty { l.append("\(m.count) notes for the coach") }
        if let r = f.routines, !r.isEmpty { l.append("\(r.count) routines") }
        return l
    }
}
