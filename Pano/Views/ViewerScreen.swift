import SwiftUI

struct ViewerScreen: View {
    let model: AppModel
    let projectID: UUID

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var showSeams = false
    @State private var zoom: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var visible: CGRect = .zero
    @State private var showInfo = false
    @State private var fullScreen = false
    @State private var editor: EditorModel?
    @State private var confirmDelete = false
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

    private let baseHeight: CGFloat = 300
    /// How long a note replaces the hint under the panorama, seconds.
    private static let noteDuration = 4.0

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
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            panorama(project)
            minimap
            Text(note?.text ?? String(localized: "Swipe to scroll · pinch to zoom"))
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(note == nil ? Theme.secondaryText : (note?.isError == true ? Theme.danger : Theme.success))
                .padding(.horizontal, 16)
            Toggle("Show seams", isOn: $showSeams)
                .font(.subheadline)
                .fixedSize()
                .tint(Theme.accent)
            Spacer(minLength: 0)
            actions(project)
        }
        .navigationTitle(project.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showInfo = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel("Technical data")
            }
        }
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

    private func panorama(_ project: PanoProject) -> some View {
        let height = baseHeight * zoom
        let width = imageWidth(height)
        return ScrollView([.horizontal, .vertical], showsIndicators: false) {
            ZStack(alignment: .topLeading) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: width, height: height)
                }
                if showSeams {
                    SeamOverlay(seams: project.seamColumns, sourceSize: CGSize(width: project.resultWidth, height: project.resultHeight))
                        .frame(width: width, height: height)
                }
            }
        }
        .onScrollGeometryChange(for: CGRect.self, of: { $0.visibleRect }) { _, rect in visible = rect }
        .frame(height: min(height, baseHeight * 1.6))
        .overlay(alignment: .bottomTrailing) {
            if image != nil {
                Button { fullScreen = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .background(Theme.Scrim.strong, in: Circle())
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Full screen")
                .padding(10)
            }
        }
        .gesture(
            MagnifyGesture()
                .onChanged { value in zoom = min(max(baseZoom * value.magnification, 1), 3) }
                .onEnded { _ in baseZoom = zoom }
        )
    }

    private func imageWidth(_ height: CGFloat) -> CGFloat {
        guard let image, image.size.height > 0 else { return 1 }
        return height * image.size.width / image.size.height
    }

    private var minimap: some View {
        let w: CGFloat = 160, h: CGFloat = 36
        let total = max(imageWidth(baseHeight * zoom), 1)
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

    // MARK: - Actions

    private func actions(_ project: PanoProject) -> some View {
        HStack {
            shareButton(project)
            Button { model.saveToPhotos(project.id) } label: { action("square.and.arrow.down", "To Photos", Theme.link) }
            Button {
                if project.canEdit {
                    editor = EditorModel(project: project) { updated in model.library.replace(updated) }
                } else {
                    note = Note(text: String(localized: "This project’s frames were not kept — editing is unavailable"), isError: true)
                }
            } label: { action("slider.horizontal.3", "Edit", project.canEdit ? Theme.accent : Theme.secondaryText) }
            Button { confirmDelete = true } label: { action("trash", "Delete", Theme.danger) }
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .overlay(alignment: .top) { Rectangle().fill(Theme.panel).frame(height: 1) }
    }

    private func action(_ symbol: String, _ title: LocalizedStringKey, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.title2)
            Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 50)
        .foregroundStyle(color)
    }

    @ViewBuilder
    private func shareButton(_ project: PanoProject) -> some View {
        let format = model.settings.values.exportFormat
        if format == .jpeg {
            // The stored result is already a JPEG: nothing to prepare.
            ShareLink(item: ProjectStore.resultURL(for: project.id)) {
                action("square.and.arrow.up", "Share", Theme.link)
            }
        } else {
            Button { share(project, as: format) } label: {
                action("square.and.arrow.up", "Share", preparingShare ? Theme.secondaryText : Theme.link)
                    .overlay { if preparingShare { ProgressView() } }
            }
            .disabled(preparingShare)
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
