import SwiftUI

struct ContentView: View {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    /// nil follows the system setting.
    private var windowScheme: ColorScheme? {
        model.showLibrary && !model.editorVisible ? model.settings.values.theme.colorScheme : .dark
    }

    var body: some View {
        ZStack {
            CameraScreen(model: model)
            if model.phase == .processing {
                ProcessingScreen(progress: model.processing)
                    .transition(.opacity)
            }
        }
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.25), value: model.phase)
        .task { await model.start() }
        .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(phase) }
        // Camera, processing and editor are always dark; the theme setting applies to the library,
        // viewer and settings.
        .onChange(of: windowScheme, initial: true) { _, scheme in WindowAppearance.apply(scheme) }
        .fullScreenCover(isPresented: $model.showLibrary) {
            LibraryRoot(model: model)
        }
    }
}

struct LibraryRoot: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationStack(path: $model.libraryPath) {
            GalleryScreen(model: model)
                .navigationDestination(for: UUID.self) { id in
                    ViewerScreen(model: model, projectID: id)
                }
        }
        .tint(Theme.link)
    }
}

#Preview {
    ContentView()
}
