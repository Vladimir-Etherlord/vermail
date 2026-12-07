import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct NewMailSoundSettings: View {
    @Bindable var store: AppPreferencesStore
    @State private var pickingFile = false
    @State private var systemNames: [String] = []

    var body: some View {
        Picker("New Mail Sound", selection: selection) {
            ForEach(displayedSystemNames, id: \.self) { name in
                Text(verbatim: name).tag(NewMailSoundSelection.system(name))
            }
            if store.preferences.newMailSoundBookmark != nil {
                Text(verbatim: store.preferences.newMailSoundName).tag(NewMailSoundSelection.file)
            }
        }
        .disabled(!store.preferences.playSounds)
        .settingsChildLabel()
        HStack {
            Button("Choose Sound File…") {
                pickingFile = true
            }
            Button("Play Sound") {
                NewMailSoundPlayer.play(store.preferences)
            }
        }
        .disabled(!store.preferences.playSounds)
        .settingsChildLabel()
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.audio]) { result in
            importSound(result)
        }
        .onAppear {
            systemNames = NewMailSoundCatalog.names(in: NewMailSoundCatalog.systemDirectories)
        }
    }

    private var displayedSystemNames: [String] {
        var names = systemNames
        let current = store.preferences.newMailSoundName
        if store.preferences.newMailSoundBookmark == nil, !names.contains(current) {
            names.append(current)
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var selection: Binding<NewMailSoundSelection> {
        Binding(
            get: {
                if store.preferences.newMailSoundBookmark != nil {
                    return .file
                }
                return .system(store.preferences.newMailSoundName)
            },
            set: { newValue in
                guard case let .system(name) = newValue else { return }
                store.preferences.newMailSoundName = name
                store.preferences.newMailSoundBookmark = nil
            }
        )
    }

    private func importSound(_ result: Result<URL, any Error>) {
        guard case let .success(url) = result else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let bookmark = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else { return }
        store.preferences.newMailSoundBookmark = bookmark
        store.preferences.newMailSoundName = url.lastPathComponent
    }
}

enum NewMailSoundSelection: Hashable {
    case system(String)
    case file
}
