import SwiftUI
import PhotosUI

struct GalleryScreen: View {
    @Bindable var model: AppModel
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var confirmDelete = false
    @State private var deleteCandidate: PanoProject?
    @State private var infoProject: PanoProject?
    @State private var rename = RenameRequest()
    @State private var showSettings = false
    @State private var importItems: [PhotosPickerItem] = []
    @State private var note: Note?

    private struct Note: Equatable {
        let text: String
        let kind: NoteBanner.Kind
    }

    /// How long a note stays above the buttons, seconds.
    private static let noteDuration = 4.0

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                if model.library.projects.isEmpty {
                    ContentUnavailableView("No panoramas yet", systemImage: "pano",
                                           description: Text("Take your first panorama with the camera."))
                        .padding(.top, 120)
                }
                LazyVStack(spacing: 18) {
                    ForEach(model.library.projects) { project in
                        if selecting {
                            Button { toggle(project.id) } label: {
                                ProjectCard(project: project, selection: selection.contains(project.id))
                            }
                            .buttonStyle(.plain)
                        } else {
                            NavigationLink(value: project.id) { ProjectCard(project: project, selection: nil) }
                                .buttonStyle(.plain)
                                .contextMenu { cardMenu(project) }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 130)
            }

            VStack(spacing: 12) {
                if let note {
                    NoteBanner(text: note.text, kind: note.kind)
                        .padding(.horizontal, 20)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if !selecting { createButtons }
            }
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
            .animation(.easeInOut(duration: 0.2), value: note)
            // The rename alert's keyboard must not push the buttons up.
            .ignoresSafeArea(.keyboard)
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Projects")
        .navigationDestination(isPresented: $showSettings) { SettingsScreen(model: model) }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    selecting.toggle()
                    selection = []
                } label: {
                    if selecting { Text("Done").fontWeight(.semibold) } else { Text("Select") }
                }
                .disabled(model.library.projects.isEmpty)
            }
            if selecting { selectionToolbar }
        }
        .tint(.primary)
        .onChange(of: importItems) { _, items in
            guard !items.isEmpty else { return }
            if items.count < 2 {
                note = Note(text: String(localized: "A panorama needs at least two photos"), kind: .info)
            } else {
                model.importPhotos(items)
            }
            importItems = []
        }
        // With a panorama open, its own screen reports the result.
        .onChange(of: model.photoSaveOutcome) { _, outcome in
            guard let outcome, model.libraryPath.isEmpty else { return }
            note = Note(text: outcome.errorText ?? String(localized: "Saved to Photos"),
                        kind: outcome.errorText == nil ? .success : .failure)
            model.clearPhotoSaveOutcome()
        }
        .task(id: note) {
            guard note != nil else { return }
            try? await Task.sleep(for: .seconds(Self.noteDuration))
            // A newer note cancels this task; it must not be cleared by the old one's timer.
            guard !Task.isCancelled else { return }
            note = nil
        }
        .renameAlert($rename) { id, name in
            Task { await model.library.rename(id, to: name) }
        }
        .sheet(item: $infoProject) { project in
            InfoScreen(project: project, developerMode: model.settings.values.developerMode)
        }
        .confirmationDialog("Delete the selected projects? Their frames and results will be deleted permanently.",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                let ids = selection
                selection = []
                selecting = false
                Task { await model.library.delete(ids) }
            }
        }
        .confirmationDialog("Delete “\(deleteCandidate?.title ?? "")”? The frames and the result will be deleted permanently.",
                            isPresented: Binding(get: { deleteCandidate != nil }, set: { if !$0 { deleteCandidate = nil } }),
                            titleVisibility: .visible, presenting: deleteCandidate) { project in
            Button("Delete", role: .destructive) {
                Task { await model.library.delete([project.id]) }
            }
        }
    }

    private var createButtons: some View {
        HStack(spacing: 14) {
            PhotosPicker(selection: $importItems, maxSelectionCount: PhotoImport.maxPhotos, selectionBehavior: .ordered,
                         matching: .images) {
                Label("Import", systemImage: "photo.badge.plus")
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 18)
                    .frame(minHeight: 52)
                    .glassEffect(.regular.interactive(), in: .capsule)
            }
            .accessibilityLabel("Import from Photos")
            .disabled(model.phase != .ready)

            Button { model.showLibrary = false } label: {
                Image(systemName: "camera")
                    .font(.title2.weight(.semibold))
                    .frame(width: 72, height: 72)
                    .background(Theme.brand, in: Circle())
                    .foregroundStyle(.black)
            }
            .accessibilityLabel("New panorama")
        }
    }

    @ToolbarContentBuilder
    private var selectionToolbar: some ToolbarContent {
        let urls = model.library.projects.filter { selection.contains($0.id) }.map { ProjectStore.resultURL(for: $0.id) }
        ToolbarItem(placement: .bottomBar) {
            ShareLink(items: urls) { Label("Share", systemImage: "square.and.arrow.up") }
                .disabled(selection.isEmpty)
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            Text("Selected: \(selection.count)")
                .font(.subheadline)
                .monospacedDigit()
                .fixedSize()
                .padding(.horizontal, 8)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                .tint(Theme.danger)
                .disabled(selection.isEmpty)
        }
    }

    @ViewBuilder
    private func cardMenu(_ project: PanoProject) -> some View {
        Button { rename.begin(project) } label: { Label("Rename", systemImage: "pencil") }
        ShareLink(item: ProjectStore.resultURL(for: project.id)) { Label("Share", systemImage: "square.and.arrow.up") }
        Button { model.saveToPhotos(project.id) } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
        Button { infoProject = project } label: { Label("Technical data", systemImage: "info.circle") }
        Divider()
        Button(role: .destructive) { deleteCandidate = project } label: { Label("Delete", systemImage: "trash") }
    }

    private func toggle(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

}

/// `selection` is nil outside selection mode, otherwise whether this project is selected.
private struct ProjectCard: View {
    let project: PanoProject
    let selection: Bool?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                ProjectThumbnail(projectID: project.id, version: project.modificationDate)
                    .frame(height: 112)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                if let selected = selection {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(selected ? Color.black : .white, Theme.brand)
                        .shadow(radius: 2)
                        .padding(8)
                }
            }
            // At accessibility text sizes the date goes under the name instead of squeezing it.
            let header = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            header {
                Text(project.title).font(.callout.weight(.semibold))
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                Text(Format.date(project.creationDate)).font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            HStack(spacing: 8) {
                Text(Format.meta(project))
                if project.edited {
                    Text("edited")
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Theme.badgeBackground, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(Theme.badgeText)
                }
            }
            .font(.footnote)
            .foregroundStyle(Theme.secondaryText)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selection == true ? .isSelected : [])
    }
}
