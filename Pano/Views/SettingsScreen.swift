import SwiftUI

struct SettingsScreen: View {
    let model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        List {
            AppearanceSection(settings: settings)
            CaptureSection(model: model, settings: settings)
            ProcessingSection(settings: settings)
            SavingSection(settings: settings)
            StorageSection(model: model)
            ResearchSection(model: model, settings: settings)
            if settings.values.developerMode {
                DeveloperSection(model: model, settings: settings)
            }
            AboutSection(settings: settings)
        }
        .listStyle(.insetGrouped)
        .tint(Theme.accent)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sections

private struct AppearanceSection: View {
    @Bindable var settings: AppSettings

    /// The language actually shown, i.e. one present in the string catalog.
    private var languageName: String {
        let code = Bundle.main.preferredLocalizations.first ?? "en"
        return Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code
    }

    var body: some View {
        Section {
            SegmentedSetting("Theme", selection: $settings.values.theme) {
                ForEach(ThemeMode.allCases) { Text($0.title).tag($0) }
            }
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                HStack {
                    Text("Language")
                    Spacer()
                    Text(languageName).foregroundStyle(Theme.secondaryText)
                    Image(systemName: "arrow.up.forward.app")
                        .foregroundStyle(Theme.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(.primary)
        } header: {
            Text("Appearance")
        } footer: {
            Text("The camera, capture and editor are always dark so they don’t distort how you judge the photo’s colours. Change the app language in iOS Settings.")
        }
    }
}

private struct CaptureSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings

    var body: some View {
        Section("Capture") {
            SettingToggle("Automatic capture", isOn: $settings.values.autoCapture,
                          note: "A frame is taken automatically once the phone has turned far enough.")
            SegmentedSetting("Frame overlap", selection: $settings.values.overlap,
                             note: "More overlap means more reliable alignment, but more frames.") {
                ForEach([0.3, 0.4, 0.5, 0.6, 0.7], id: \.self) { Text(verbatim: "\(Int($0 * 100)) %").tag($0) }
            }
            SegmentedSetting("Maximum frames", selection: $settings.values.maxFrames) {
                ForEach([8, 12, 16, 24, 32], id: \.self) { Text(verbatim: "\($0)").tag($0) }
            }
            SegmentedSetting("Frame resolution",
                             selection: Binding(get: { settings.values.resolution }, set: { model.setResolution($0) }),
                             note: "Larger frames give a more detailed panorama, but processing takes longer and the project takes more space. 4K panoramas have at most 16 frames.") {
                ForEach(CaptureResolution.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
            }
            SettingToggle("Vibrate on capture", isOn: $settings.values.haptics)
            SettingToggle("Horizon line on camera", isOn: $settings.values.showHorizon)
        }
    }
}

/// The methods fill a screen of their own: they are chosen rarely, and mostly to compare results.
private struct ProcessingSection: View {
    let settings: AppSettings

    var body: some View {
        Section("Processing") {
            NavigationLink {
                ProcessingMethodsScreen(settings: settings)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Processing methods")
                    Text(verbatim: summary).font(.footnote).foregroundStyle(Theme.secondaryText)
                }
            }
        }
    }

    private var summary: String {
        let stitch = settings.values.stitch
        return [stitch.alignment.title, stitch.seam.title, stitch.blend.title].joined(separator: " · ")
    }
}

private struct ProcessingMethodsScreen: View {
    @Bindable var settings: AppSettings

    var body: some View {
        List {
            Section("Alignment") {
                SegmentedSetting("Alignment model", selection: $settings.values.stitch.estimateRoll) {
                    Text("Shift").tag(false)
                    Text("Shift + roll").tag(true)
                }
                MethodPicker("Refinement method", selection: $settings.values.stitch.alignment,
                             hint: settings.values.stitch.alignment.hint) {
                    ForEach(AlignmentMethod.allCases) { Text($0.title).tag($0) }
                }
                SettingToggle("Camera rotation model", isOn: $settings.values.stitch.rotationModel,
                              note: "Each frame gets three rotation angles, so a panorama shot with the phone tilted up or down comes out straight.")
                SettingToggle("Align frames along seams", isOn: $settings.values.stitch.seamAlignment,
                              note: "Near each seam the frames are shifted slightly towards each other, so lines that cross the seam (ceiling edges, cabinets, frames) meet.")
            }
            Section("Seams and blending") {
                MethodPicker("Seam finding", selection: $settings.values.stitch.seam, hint: settings.values.stitch.seam.hint) {
                    ForEach(SeamMethod.allCases) { Text($0.title).tag($0) }
                }
                MethodPicker("Blending", selection: $settings.values.stitch.blend, hint: settings.values.stitch.blend.hint) {
                    ForEach(BlendMethod.allCases) { Text($0.title).tag($0) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Seam smoothing length")
                        Spacer()
                        Text("\(String(Int(settings.values.smoothingLength))) px")
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Slider(value: $settings.values.smoothingLength, in: 100...400, step: 10)
                        .accessibilityLabel("Seam smoothing length")
                    Text("ℓ = 1/√λ: how many pixels from a seam the brightness correction spreads.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                }
                .disabled(settings.values.stitch.blend != .poisson)
            }
            Section {
                SettingToggle("Exposure compensation", isOn: $settings.values.stitch.exposureCompensation)
                SettingToggle("Level the horizon", isOn: $settings.values.stitch.straighten)
                SettingToggle("Remove moving objects", isOn: $settings.values.stitch.removeGhosts,
                              note: "The seam goes around people and cars that moved between frames, so they are not cut in half or doubled.")
            } header: {
                Text("Corrections")
            } footer: {
                Text("Applies to new panoramas. Edited projects are re-stitched with the settings they were captured with.")
            }
        }
        .listStyle(.insetGrouped)
        .tint(Theme.accent)
        .navigationTitle("Processing methods")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SavingSection: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Section("Saving") {
            SettingToggle("Save to Photos automatically", isOn: $settings.values.autoSaveToPhotos)
            SegmentedSetting("Export format", selection: $settings.values.exportFormat) {
                ForEach(ExportFormat.allCases) { Text(verbatim: $0.title).tag($0) }
            }
            SettingToggle("Keep source frames", isOn: $settings.values.keepFrames,
                          note: "Needed for the fragment editor. Without frames a project takes several times less space.")
        }
    }
}

private struct StorageSection: View {
    let model: AppModel
    @State private var storageBytes: Int64?
    @State private var confirmDeleteAll = false

    var body: some View {
        Section("Storage") {
            HStack {
                Text("Projects")
                Spacer()
                Text(storageText)
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondaryText)
            }
            Button("Delete all projects", role: .destructive) { confirmDeleteAll = true }
                .disabled(model.library.projects.isEmpty)
        }
        .task(id: model.library.projects.count) {
            storageBytes = await Task.detached(priority: .utility) { ProjectStore.totalSize() }.value
        }
        .confirmationDialog("Delete all projects? Frames and panoramas will be deleted permanently.",
                            isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) {
                model.deleteAllProjects()
            }
        }
    }

    private var storageText: String {
        guard let bytes = storageBytes else { return "…" }
        let megabytes = Double(bytes) / 1_048_576
        return megabytes < 1
            ? String(localized: "less than 1 MB")
            : String(localized: "\(Format.number(megabytes, megabytes < 10 ? 1 : 0)) MB")
    }
}

private struct ResearchSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings
    @State private var csvURL: URL?
    @State private var confirmReset = false

    var body: some View {
        Section("For research") {
            SettingToggle("Show technical data after processing", isOn: $settings.values.showInfoAfterProcessing,
                          note: "Alignment method, roll, RMS and stage times for every panorama.")
            if let csvURL {
                ShareLink(item: csvURL) {
                    HStack {
                        Text("Export measurement log")
                        Spacer()
                        Text(verbatim: "CSV").foregroundStyle(Theme.secondaryText)
                    }
                }
                .disabled(model.library.projects.isEmpty)
            }
            Button("Reset settings") { confirmReset = true }
        }
        .task(id: model.library.projects.map(\.modificationDate)) {
            let projects = model.library.projects
            csvURL = await Task.detached(priority: .utility) { try? DeveloperExport.measurementsFile(projects) }.value
        }
        .confirmationDialog("Reset all settings to their defaults?", isPresented: $confirmReset,
                            titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                model.resetSettings()
            }
        }
    }
}

private struct DeveloperSection: View {
    let model: AppModel
    @Bindable var settings: AppSettings
    @State private var archiveURL: URL?
    @State private var archiving = false
    @State private var archiveError: String?

    var body: some View {
        Section {
            SettingToggle("Gyroscope log during capture", isOn: $settings.values.developerMotionLog)
            if let archiveURL {
                ShareLink(item: archiveURL) {
                    Label("Send archive of all projects", systemImage: "square.and.arrow.up")
                }
            } else {
                Button(action: prepareArchive) {
                    HStack {
                        Text("Prepare archive of all projects (ZIP)")
                        if archiving { Spacer(); ProgressView() }
                    }
                }
                .disabled(archiving || model.library.projects.isEmpty)
            }
            if let archiveError {
                Text(archiveError).font(.footnote).foregroundStyle(Theme.danger)
            }
            Button("Turn off developer mode", role: .destructive) {
                settings.values.developerMode = false
            }
        } header: {
            Text("Developer mode")
        } footer: {
            Text("Frames are always kept, together with camera parameters (capture.json) and the gyroscope log (motion.csv). The Projects folder is also available in the Files app and in Finder when the phone is connected by cable. A method comparison appears on the technical data screen.")
        }
        // An archive prepared earlier does not contain new or changed projects.
        .onChange(of: model.library.projects.map(\.modificationDate)) { archiveURL = nil }
    }

    private func prepareArchive() {
        archiving = true
        archiveError = nil
        Task {
            do {
                archiveURL = try await Task.detached(priority: .userInitiated) { try DeveloperExport.archiveAll() }.value
            } catch {
                archiveError = error.localizedDescription
            }
            archiving = false
        }
    }
}

private struct AboutSection: View {
    @Bindable var settings: AppSettings
    @State private var versionTaps = 0
    @State private var developerNote: String?

    private static let developerTaps = 7
    private static let hintAfterTaps = 4

    var body: some View {
        Section("About") {
            HStack {
                Text("Version")
                Spacer()
                Text(verbatim: version).foregroundStyle(Theme.secondaryText)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: registerVersionTap)
            if let developerNote {
                Text(developerNote).font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Thesis")
                Text("Variational algorithms for building panoramic images · Oles Honchar Dnipro National University, 2026")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .onChange(of: settings.values.developerMode) { _, enabled in
            if !enabled {
                versionTaps = 0
                developerNote = nil
            }
        }
    }

    private func registerVersionTap() {
        guard !settings.values.developerMode else { return }
        versionTaps += 1
        if versionTaps >= Self.developerTaps {
            settings.values.developerMode = true
            developerNote = String(localized: "Developer mode is on")
        } else if versionTaps >= Self.hintAfterTaps {
            developerNote = String(localized: "\(Self.developerTaps - versionTaps) more taps to turn on developer mode")
        }
    }

    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }
}

// MARK: - Setting rows

private struct SettingToggle: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool
    var note: LocalizedStringKey?

    init(_ title: LocalizedStringKey, isOn: Binding<Bool>, note: LocalizedStringKey? = nil) {
        self.title = title
        _isOn = isOn
        self.note = note
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(title, isOn: $isOn)
            if let note {
                Text(note).font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
    }
}

private struct MethodPicker<Value: Hashable, Options: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let hint: String
    @ViewBuilder let options: Options

    init(_ title: LocalizedStringKey, selection: Binding<Value>, hint: String, @ViewBuilder options: () -> Options) {
        self.title = title
        _selection = selection
        self.hint = hint
        self.options = options()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(title, selection: $selection) { options }
                .pickerStyle(.menu)
            Text(hint).font(.footnote).foregroundStyle(Theme.secondaryText)
        }
    }
}

private struct SegmentedSetting<Value: Hashable, Options: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    var note: LocalizedStringKey?
    @ViewBuilder let options: Options

    init(_ title: LocalizedStringKey, selection: Binding<Value>, note: LocalizedStringKey? = nil,
         @ViewBuilder options: () -> Options) {
        self.title = title
        _selection = selection
        self.note = note
        self.options = options()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
            Picker(title, selection: $selection) { options }
                .pickerStyle(.segmented)
                .labelsHidden()
            if let note {
                Text(note).font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.vertical, 2)
    }
}
