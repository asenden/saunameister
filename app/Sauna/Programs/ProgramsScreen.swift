import SaunaKit
import SwiftUI

/// "Programme": the Klafs programs grouped by mode. Tapping one takes its values to the main
/// screen (the bridge starts nothing); swipe to rename or delete (after confirming); "+" saves the current settings.
struct ProgramsScreen: View {
    let model: ProgramsModel
    let sauna: SaunaModel
    let onSelected: () -> Void

    @State private var renaming: Program?
    @State private var deleting: Program?
    @State private var adding = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .listRowBackground(Color.clear)
                }
                ForEach(model.grouped, id: \.0) { mode, programs in
                    if !programs.isEmpty {
                        Section(mode.displayName) {
                            ForEach(programs) { program in
                                row(program)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(ModeTheme(sauna.status?.mode).background)
            .overlay {
                if model.programs.isEmpty && model.isLoading { ProgressView() }
            }
            .navigationTitle("Programme")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Aus aktuellen Einstellungen", systemImage: "plus") {
                        name = ""
                        adding = true
                    }
                }
            }
            .alert("Neues Programm", isPresented: $adding) {
                TextField("Name", text: $name)
                Button("Abbrechen", role: .cancel) {}
                Button("Anlegen") {
                    let entered = name
                    Task { await model.add(name: entered) }
                }
            } message: {
                Text("Aus aktuellen Einstellungen")
            }
            .alert("Umbenennen", isPresented: isRenaming, presenting: renaming) { program in
                TextField("Name", text: $name)
                Button("Abbrechen", role: .cancel) {}
                Button("Sichern") {
                    let entered = name
                    Task { await model.rename(program, to: entered) }
                }
            }
            .confirmationDialog(
                deleting.map { "Programm „\($0.name)“ löschen?" } ?? "",
                isPresented: isDeleting, titleVisibility: .visible, presenting: deleting
            ) { program in
                Button("Löschen", role: .destructive) {
                    Task { await model.delete(program) }
                }
                Button("Abbrechen", role: .cancel) {}
            }
            .refreshable { await model.load() }
            .task { await model.load() }
        }
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private func row(_ program: Program) -> some View {
        Button {
            Task {
                guard let status = await model.select(program) else { return }
                sauna.accept(status)
                onSelected()
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(program.name).foregroundStyle(.primary)
                    Text(details(program)).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if program.isDefault {
                    Image(systemName: "star.fill")
                        .foregroundStyle(ModeTheme(program.mode).accent)
                        .accessibilityLabel("Standard")
                }
            }
        }
        .swipeActions(edge: .trailing) {
            // No destructive role: that would slide the row away before the dialog.
            Button("Löschen", systemImage: "trash") {
                deleting = program
            }
            .tint(.red)
            Button("Umbenennen", systemImage: "pencil") {
                name = program.name
                renaming = program
            }
            .tint(.gray)
        }
    }

    private func details(_ program: Program) -> String {
        switch program.mode {
        case .sauna: "\(program.temperature)°"
        case .sanarium: "\(program.temperature)° · Feuchte \(program.humLevel)"
        case .infrared: "\(program.temperature)° · IR \(program.irLevel)"
        }
    }
}

#Preview {
    let session = PreviewData.session(.off)
    ProgramsScreen(model: session.programs, sauna: session.sauna) {}
}
