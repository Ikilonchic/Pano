import SwiftUI
import PhotosUI

struct GalleryScreen: View {
    @Bindable var model: AppModel
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var confirmDelete = false
    @State private var showSettings = false
    @State private var importItems: [PhotosPickerItem] = []
    @State private var importNote = false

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
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 110)
            }

            if selecting {
                selectionBar
            } else {
                createButtons
            }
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
        }
        .onChange(of: importItems) { _, items in
            guard !items.isEmpty else { return }
            if items.count < 2 {
                importNote = true
            } else {
                model.importPhotos(items)
            }
            importItems = []
        }
        .alert("Choose at least two photos.", isPresented: $importNote) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Select overlapping photos in shooting order, left to right.")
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
    }

    private var createButtons: some View {
        HStack(spacing: 14) {
            PhotosPicker(selection: $importItems, maxSelectionCount: PhotoImport.maxPhotos, selectionBehavior: .ordered,
                         matching: .images) {
                Label("Import", systemImage: "photo.badge.plus")
                    .font(.headline)
                    .padding(.horizontal, 18)
                    .frame(height: 52)
                    .background(Theme.panelRaised, in: Capsule())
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
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity)
    }

    private var selectionBar: some View {
        let urls = model.library.projects.filter { selection.contains($0.id) }.map { ProjectStore.resultURL(for: $0.id) }
        return HStack(spacing: 10) {
            ShareLink(items: urls) {
                Text("Share")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(selection.isEmpty)
            Button(role: .destructive) { confirmDelete = true } label: {
                Group {
                    if selection.isEmpty { Text("Delete") } else { Text("Delete (\(selection.count))") }
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(selection.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(.bar)
    }

    private func toggle(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

}

/// `selection` is nil outside selection mode, otherwise whether this project is selected.
private struct ProjectCard: View {
    let project: PanoProject
    let selection: Bool?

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
                        .foregroundStyle(selected ? Theme.accent : .white)
                        .shadow(radius: 2)
                        .padding(8)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(project.title).font(.callout.weight(.semibold))
                Spacer()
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
