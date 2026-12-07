import SwiftUI

/// Gyro-rate parts (guides, progress) are separate views so each motion update re-renders only them,
/// not the whole screen with the camera preview.
struct CameraScreen: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                CameraPreview(session: model.camera.session)
                    .clipped()
                CaptureGuides(model: model)
                VStack {
                    if model.phase == .capturing { CaptureProgressPanel(model: model) } else { topBar }
                    Spacer()
                    CaptureHint(model: model)
                        .padding(.bottom, 28)
                }
            }
            Group {
                if model.phase == .capturing { CaptureControls(model: model) } else { ReadyControls(model: model) }
            }
            .frame(height: 150)
            .frame(maxWidth: .infinity)
            .background(Color.black)
        }
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea(edges: .bottom)
        .sheet(isPresented: $model.showHelp) { CaptureHelpSheet() }
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            RoundIconButton(symbol: "square.grid.2x2", label: "Projects") { model.openLibrary() }
            Spacer(minLength: 8)
            ResolutionChip(model: model)
            Spacer(minLength: 8)
            RoundIconButton(symbol: "questionmark.circle", label: "Help") { model.showHelp = true }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

// MARK: - Frame resolution

/// Shows the frame size and the frame limit that follows from it; a tap switches to the next size.
private struct ResolutionChip: View {
    let model: AppModel

    private var resolution: CaptureResolution { model.settings.values.resolution }

    var body: some View {
        Button {
            let all = CaptureResolution.allCases
            let next = ((all.firstIndex(of: resolution) ?? 0) + 1) % all.count
            model.setResolution(all[next])
        } label: {
            // Side by side while it fits; at large text sizes the limit moves under the size.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    size
                    Text(verbatim: "·")
                    limit
                }
                VStack(spacing: 0) {
                    size
                    limit
                }
            }
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(Theme.Scrim.light, in: RoundedRectangle(cornerRadius: 22))
            .contentShape(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .disabled(model.phase != .ready)
        .sensoryFeedback(.selection, trigger: resolution)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Frame resolution")
        .accessibilityValue(Text(verbatim: "\(resolution.rawValue), ") + Text("up to \(model.maxFrames) frames"))
        .accessibilityHint("Switches to the next frame size")
        .accessibilityAddTraits(.isButton)
    }

    private var size: some View {
        Text(verbatim: resolution.rawValue).foregroundStyle(Theme.brand)
    }

    private var limit: some View {
        Text("up to \(model.maxFrames) frames").monospacedDigit()
    }
}

// MARK: - Help

private struct CaptureHelpSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    step(1, "Stand in one place", "Hold the phone upright, at eye level.")
                    step(2, "Tap the yellow button and turn",
                         "Slowly, to the left or right. Keep the centre on the yellow mark — frames are taken automatically.")
                    step(3, "The red button finishes",
                         "The panorama is stitched by itself and appears in your projects.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .navigationTitle("How to take a panorama")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(verbatim: "\(number)")
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(.black)
                .padding(8)
                .background(Theme.brand, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Capture progress

private struct CaptureProgressPanel: View {
    let model: AppModel
    private let stripHeight: CGFloat = 40
    private let previewHeight: CGFloat = 64

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Frames: \(model.frameCount) of \(model.maxFrames)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(verbatim: "\(model.sweptDegrees)°")
                    .font(.subheadline)
                    .monospacedDigit()
            }
            if let preview = model.livePreview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: previewHeight, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
            } else {
            GeometryReader { geo in
                let thumbWidth = (geo.size.width - CGFloat(model.maxFrames - 1)) / CGFloat(model.maxFrames)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.12))
                    HStack(spacing: 1) {
                        ForEach(Array(model.captureThumbnails.enumerated()), id: \.offset) { _, thumb in
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                                .frame(width: thumbWidth, height: stripHeight)
                                .clipped()
                        }
                    }
                    Rectangle()
                        .fill(Theme.accent)
                        .frame(width: 3, height: stripHeight)
                        .offset(x: min(geo.size.width - 3, CGFloat(model.captureThumbnails.count) * (thumbWidth + 1)))
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .frame(height: stripHeight)
            .accessibilityHidden(true)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .background(Theme.Scrim.strong)
    }
}

// MARK: - Guides

private struct CaptureGuides: View {
    let model: AppModel
    /// Target's distance from the centre at the start of a turn and the direction arrow offset, in points.
    private let targetTravel: CGFloat = 120
    private let arrowOffset: CGFloat = 52

    private var capturing: Bool { model.phase == .capturing }

    /// On-screen position of the first frame's level: pitching up by θ moves the scene down by f·tan θ
    /// (f = focal length in screen points); rolling clockwise rotates the scene the other way.
    private func levelTransform(in size: CGSize) -> (offset: CGFloat, angle: Double) {
        guard let deviation = model.levelDeviation else { return (0, 0) }
        let frame = model.levelGeometry
        // The camera preview is aspect-fill.
        let scale = max(size.width / CGFloat(frame.width), size.height / CGFloat(frame.height))
        let focal = CGFloat(frame.focalLength) * scale
        let offset = focal * CGFloat(tan(deviation.pitch))
        return (min(max(offset, -size.height / 2), size.height / 2), -deviation.roll)
    }

    var body: some View {
        ZStack {
            if model.settings.values.showHorizon || model.captureIssue != nil {
                GeometryReader { geo in
                    let level = levelTransform(in: geo.size)
                    Rectangle()
                        .fill(model.captureIssue != nil ? Theme.danger : Theme.accent.opacity(capturing ? 0.85 : 0.55))
                        .frame(height: 2)
                        .padding(.horizontal, 24)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .rotationEffect(.radians(level.angle))
                        .offset(y: level.offset)
                        .animation(.linear(duration: 0.08), value: level.offset)
                }
            }
            Circle()
                .stroke(capturing ? Color.white : Theme.accent, lineWidth: 2)
                .frame(width: 24, height: 24)
            if capturing && model.motionAvailable && model.frameCount > 0 && model.autoCapture && model.turnDirectionKnown {
                Circle()
                    .fill(model.captureIssue != nil ? Theme.danger : Theme.accent)
                    .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 3))
                    .frame(width: 32, height: 32)
                    .offset(x: model.turnSign * (1 - model.nextShotProgress) * targetTravel)
                    .animation(.linear(duration: 0.1), value: model.nextShotProgress)
                Image(systemName: model.turnSign > 0 ? "arrow.right" : "arrow.left")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .offset(x: model.turnSign * arrowOffset)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Hint

private struct CaptureHint: View {
    let model: AppModel

    var body: some View {
        if let error = model.errorMessage {
            bubble(Text(error), background: Theme.danger.opacity(0.9))
        } else if let text = model.cameraUnavailableText {
            bubble(Text(text), background: Theme.Scrim.strong)
        } else if let issue = model.captureIssue {
            warning(issueText(issue))
        } else if model.phase == .capturing && model.turnFurtherHint {
            warning(Text("Turn the phone further before the next frame"))
        } else if model.phase == .capturing {
            VStack(spacing: 8) {
                bubble(model.motionAvailable && model.autoCapture
                       ? turnHint
                       : Text("Use the Frame button,\noverlapping by about \(Int(model.settings.values.overlap * 100))%"),
                       background: Theme.Scrim.medium)
                // Near objects shift more than far ones (parallax), so seams on them are visible.
                if model.closeRange {
                    bubble(Text("Objects are close: turn the phone around its camera, not around yourself"),
                           background: Theme.Scrim.strong)
                }
            }
        } else if model.phase == .ready && model.cameraReady {
            bubble(Text("Hold the phone upright\nand tap the button to start"), background: Theme.Scrim.medium)
        }
    }

    private func issueText(_ issue: CaptureIssue) -> Text {
        switch issue {
        case .tilted: return Text("The phone is tilted: hold it upright and level")
        case .offLevel: return Text("Bring the phone back to the level line")
        case .tooFast: return Text("Slower")
        case .tooFar: return Text("Turn back a little: too little overlap with the previous frame")
        case .wrongDirection:
            return model.turnSign > 0 ? Text("Keep turning to the right") : Text("Keep turning to the left")
        }
    }

    private func warning(_ text: Text) -> some View {
        text
            .font(.callout.weight(.bold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Theme.danger, in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
    }

    private var turnHint: Text {
        guard model.turnDirectionKnown else {
            return Text("Turn the phone to the left or right,\nkeeping the centre on the yellow mark")
        }
        return model.turnSign > 0
            ? Text("Turn the phone to the right,\nkeeping the centre on the yellow mark")
            : Text("Turn the phone to the left,\nkeeping the centre on the yellow mark")
    }

    private func bubble(_ text: Text, background: Color) -> some View {
        text
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(background, in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
    }
}

// MARK: - Buttons

private struct ShutterButton<Center: View>: View {
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void
    @ViewBuilder let center: Center

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(.white, lineWidth: 4).frame(width: 80, height: 80)
                center
            }
        }
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct CaptureControls: View {
    let model: AppModel

    var body: some View {
        HStack {
            Button("Cancel") { model.cancelCapture() }
                .frame(minWidth: 96, minHeight: 44, alignment: .leading)
            Spacer()
            ShutterButton(accessibilityLabel: "Finish capture", action: model.finishCapture) {
                RoundedRectangle(cornerRadius: 6).fill(Theme.danger).frame(width: 30, height: 30)
            }
            Spacer()
            Button("Frame") { model.shoot() }
                .frame(minWidth: 96, minHeight: 44, alignment: .trailing)
                .opacity(model.captureIssue == nil ? 1 : 0.4)
                .accessibilityLabel("Take frame manually")
        }
        .font(.callout)
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}

private struct ReadyControls: View {
    @Bindable var model: AppModel
    /// Grows with the text, but not so far that it reaches the shutter.
    @ScaledMetric(relativeTo: .caption) private var scaledSideButtonSize: CGFloat = 52
    private var sideButtonSize: CGFloat { min(scaledSideButtonSize, 84) }

    var body: some View {
        ZStack {
            ShutterButton(accessibilityLabel: "Start panorama capture", action: model.startCapture) {
                Circle().fill(Theme.accent).frame(width: 62, height: 62)
            }
            .disabled(model.phase != .ready || !model.cameraReady || model.captureIssue != nil)
            HStack {
                Button { model.openLatest() } label: {
                    if let latest = model.library.projects.first {
                        ProjectThumbnail(projectID: latest.id, version: latest.modificationDate)
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.8), lineWidth: 2))
                    } else {
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(.white.opacity(0.3), lineWidth: 2)
                            .frame(width: 52, height: 52)
                    }
                }
                .disabled(model.library.projects.isEmpty)
                .accessibilityLabel("Latest panorama")
                Spacer()
                Button { model.autoCapture.toggle() } label: {
                    Group { if model.autoCapture { Text("AUTO") } else { Text("MANUAL") } }
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.horizontal, 4)
                        .frame(width: sideButtonSize, height: sideButtonSize)
                        .background(.white.opacity(0.14), in: Circle())
                        .foregroundStyle(model.autoCapture ? Theme.accent : .white)
                }
                .accessibilityLabel("Automatic capture")
                .accessibilityValue(model.autoCapture ? Text("on") : Text("off"))
            }
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 24)
    }
}
