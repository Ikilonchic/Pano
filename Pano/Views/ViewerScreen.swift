import SwiftUI

struct ViewerScreen: View {
    let model: AppModel
    let projectID: UUID

    @Environment(\.dismiss) private var dismiss
    @AppStorage("pano.viewerHintSeen") private var hintSeen = false
    @ScaledMetric(relativeTo: .body) private var fullScreenButtonSize: CGFloat = 44
    @State private var image: UIImage?
    @State private var showSeams = false
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var viewport: CGSize = .zero
    @State private var visible: CGRect = .zero
    @State private var showInfo = false
    @State private var fullScreen = false
    @State private var editor: EditorModel?
    @State private var confirmDelete = false
    @State private var rename = RenameRequest()
    @State private var note: Note?
    @State private var preparingShare = false
    @State private var sharedFile: SharedFile?

    private struct Note: Equatable {
        let text: String
        let isError: Bool
    }

    /// An export copy that is ready to hand to the share sheet.
    private struct SharedFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private static let maxZoom: CGFloat = 3
    /// How long a note stays over the panorama, seconds.
    private static let noteDuration = 4.0
    /// Scrolling this far counts as having found the gesture, points.
    private static let hintScrollDistance: CGFloat = 40

    var body: some View {
        Group {
            if let project = model.library.project(projectID) {
                content(project)
            } else {
                Theme.background
            }
        }
        .background(Theme.background.ignoresSafeArea())
    }

    private func content(_ project: PanoProject) -> some View {
        VStack(spacing: 12) {
            panorama(project)
            minimap
                .padding(.bottom, 8)
        }
        .navigationTitle(project.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle(isOn: $showSeams) { Label("Show seams", systemImage: "rectangle.split.3x1") }
                    Button { showInfo = true } label: { Label("Technical data", systemImage: "info.circle") }
                    Button { rename.begin(project) } label: { Label("Rename", systemImage: "pencil") }
                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                shareButton(project)
                Button { model.saveToPhotos(project.id) } label: {
                    Label("Save to Photos", systemImage: "square.and.arrow.down")
                }
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button {
                    if project.canEdit {
                        editor = EditorModel(project: project) { updated in model.library.replace(updated) }
                    } else {
                        note = Note(text: String(localized: "This project’s frames were not kept — editing is unavailable"), isError: true)
                    }
                } label: {
                    Text("Edit")
                }
            }
        }
        .tint(.primary)
        .task(id: project.modificationDate) {
            let resultURL = ProjectStore.resultURL(for: project.id)
            image = await Task.detached(priority: .userInitiated) { UIImage(contentsOfFile: resultURL.path) }.value
            if model.pendingInfoProject == project.id {
                model.pendingInfoProject = nil
                showInfo = true
            }
        }
        .task(id: note) {
            guard note != nil else { return }
            try? await Task.sleep(for: .seconds(Self.noteDuration))
            // A newer note cancels this task; it must not be cleared by the old one's timer.
            guard !Task.isCancelled else { return }
            note = nil
        }
        .onChange(of: model.photoSaveOutcome, initial: true) { _, outcome in
            guard let outcome, outcome.projectID == projectID else { return }
            note = Note(text: outcome.errorText ?? String(localized: "Saved to Photos"), isError: outcome.errorText != nil)
            model.clearPhotoSaveOutcome()
        }
        .sheet(item: $sharedFile) { file in
            ActivityView(url: file.url) { sharedFile = nil }
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $fullScreen) {
            if let image { FullScreenPanorama(image: image) }
        }
        .sheet(isPresented: $showInfo) {
            InfoScreen(project: project, developerMode: model.settings.values.developerMode)
        }
        .onChange(of: editor != nil) { _, visible in model.editorVisible = visible }
        .fullScreenCover(item: $editor) { editor in
            EditorRoot(model: editor)
        }
        .renameAlert($rename) { id, name in
            Task { await model.library.rename(id, to: name) }
        }
        .confirmationDialog("Delete “\(project.title)”? The frames and the result will be deleted permanently.",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    await model.library.delete([project.id])
                    if model.library.project(project.id) == nil { dismiss() }
                }
            }
        }
    }

    // MARK: - Panorama

    /// The panorama fills all the height the screen has left; zooming enlarges it from there.
    private func panorama(_ project: PanoProject) -> some View {
        let height = max(viewport.height, 1) * zoom
        let width = imageWidth(height)
        return ScrollView([.horizontal, .vertical], showsIndicators: false) {
            ZStack(alignment: .topLeading) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: width, height: height)
                        .accessibilityLabel(Text("Panorama"))
                }
                if showSeams {
                    SeamOverlay(seams: project.seamColumns, sourceSize: CGSize(width: project.resultWidth, height: project.resultHeight))
                        .frame(width: width, height: height)
                }
            }
            // A panorama narrower than the screen sits in the middle.
            .frame(minWidth: viewport.width, minHeight: viewport.height)
        }
        .onScrollGeometryChange(for: CGRect.self, of: { $0.visibleRect }) { _, rect in
            visible = rect
            if !hintSeen, rect.minX > Self.hintScrollDistance { hintSeen = true }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { viewport = $0 }
        .overlay(alignment: .top) {
            if let note {
                NoteBanner(text: note.text, kind: note.isError ? .failure : .success)
                    .padding(12)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if image != nil, !hintSeen, note == nil { gestureHint }
        }
        .overlay(alignment: .bottomTrailing) {
            if image != nil {
                Button { fullScreen = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.body.weight(.semibold))
                        .frame(width: fullScreenButtonSize, height: fullScreenButtonSize)
                        .background(Theme.Scrim.strong, in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Full screen")
                .padding(10)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: note)
        .animation(.easeInOut(duration: 0.2), value: hintSeen)
        .gesture(
            MagnifyGesture()
                .onChanged { value in zoom = min(max(baseZoom * value.magnification, 1), Self.maxZoom) }
                .onEnded { _ in baseZoom = zoom }
        )
    }

    /// Shown until the panorama has been scrolled or the hint closed, once per installation.
    private var gestureHint: some View {
        Button { hintSeen = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "hand.draw")
                Text("Swipe to scroll the panorama")
                Image(systemName: "xmark").font(.caption.weight(.bold)).opacity(0.7)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Closes the hint")
        // Clear of the full-screen button in the corner.
        .padding(.bottom, fullScreenButtonSize + 20)
        .padding(.horizontal, 12)
        .transition(.opacity)
    }

    private func imageWidth(_ height: CGFloat) -> CGFloat {
        guard let image, image.size.height > 0 else { return 1 }
        return height * image.size.width / image.size.height
    }

    private var minimap: some View {
        let w: CGFloat = 160, h: CGFloat = 36
        let total = max(imageWidth(max(viewport.height, 1) * zoom), 1)
        let fx = visible.minX / total, fw = min(1, visible.width / total)
        return ZStack(alignment: .leading) {
            if let image {
                Image(uiImage: image).resizable().frame(width: w, height: h).opacity(0.55)
            }
            RoundedRectangle(cornerRadius: 4)
                .stroke(.white, lineWidth: 2)
                .frame(width: max(8, w * fw), height: h - 2)
                .offset(x: max(0, min(w - w * fw, w * fx)))
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.separator))
        .accessibilityHidden(true)
    }

    // MARK: - Sharing

    @ViewBuilder
    private func shareButton(_ project: PanoProject) -> some View {
        let format = model.settings.values.exportFormat
        if format == .jpeg {
            // The stored result is already a JPEG: nothing to prepare.
            ShareLink(item: ProjectStore.resultURL(for: project.id)) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        } else if preparingShare {
            ProgressView().accessibilityLabel("Preparing the file…")
        } else {
            Button { share(project, as: format) } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
    }

    /// HEIC and PNG copies are encoded only when the panorama is actually shared: it is slow and the
    /// file is large. A failure is reported instead of quietly sharing the JPEG.
    private func share(_ project: PanoProject, as format: ExportFormat) {
        preparingShare = true
        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try ProjectStore.exportFile(project, format: format)
                }.value
                sharedFile = SharedFile(url: url)
            } catch {
                note = Note(text: error.localizedDescription, isError: true)
            }
            preparingShare = false
        }
    }
}

private struct FullScreenPanorama: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var showsControls = true

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            let width = image.size.height > 0 ? height * image.size.width / image.size.height : geo.size.width
            ScrollView(.horizontal, showsIndicators: false) {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: width, height: height)
                    .accessibilityLabel(Text("Panorama"))
            }
            .defaultScrollAnchor(.center)
            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { showsControls.toggle() } }
        }
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            if showsControls {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(Theme.Scrim.strong, in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Close")
                .padding(16)
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showsControls)
        .environment(\.colorScheme, .dark)
    }
}
