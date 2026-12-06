import SwiftUI

struct EditorRoot: View {
    let model: EditorModel
    @State private var showAdjust = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            EditorScreen(model: model, showAdjust: $showAdjust, close: { dismiss() })
                .navigationDestination(isPresented: $showAdjust) {
                    AdjustScreen(model: model)
                }
        }
        .environment(\.colorScheme, .dark)
        .task { model.load() }
    }
}

struct EditorScreen: View {
    @Bindable var model: EditorModel
    @Binding var showAdjust: Bool
    let close: () -> Void
    @State private var confirmCancel = false
    @State private var showingSaved = false

    var body: some View {
        VStack(spacing: 0) {
            preview
            ScrollView {
                VStack(spacing: 14) {
                    HStack(spacing: 8) {
                        Picker("Mode", selection: $model.mode) {
                            ForEach(EditorModel.Mode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Button {
                            model.beginAdjusting()
                            showAdjust = true
                        } label: {
                            Label("Adjust", systemImage: "slider.horizontal.3")
                        }
                        .buttonStyle(PillButtonStyle(foreground: Theme.accent, background: Theme.panel))
                    }
                    .padding(.horizontal, 16)
                    .disabled(!model.canEdit)

                    strip
                    inspector

                    Text("Done stitches the panorama at full resolution and saves the project")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                }
                .padding(.top, 14)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Editor")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Cancel") { if model.hasUnsavedChanges { confirmCancel = true } else { close() } }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") {
                    if model.hasUnsavedChanges { model.save(completion: close) } else { close() }
                }
                .fontWeight(.semibold)
                .foregroundStyle(Theme.accent)
                .disabled(model.isSaving)
            }
        }
        .confirmationDialog("Discard all changes in the editor?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { close() }
            Button("Keep editing", role: .cancel) {}
        }
        .alert("Editor", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
    }

    // MARK: - Preview with fragments

    private var preview: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Theme.canvas
                if let image = showingSaved ? model.savedImage : model.previewImage {
                    let fitted = fit(image.size, in: geo.size)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image).resizable().frame(width: fitted.width, height: fitted.height)
                        if !showingSaved && model.mode == .fragments {
                            fragments(size: fitted)
                        } else if !showingSaved && model.mode == .seams {
                            SeamOverlay(seams: model.previewSeams, sourceSize: model.previewSize)
                                .frame(width: fitted.width, height: fitted.height)
                        }
                    }
                    .frame(width: fitted.width, height: fitted.height)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                if model.isSaving {
                    HStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text("Stitching at full resolution…")
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Theme.Scrim.strong, in: Capsule())
                    .foregroundStyle(.white)
                    .padding(8)
                } else if model.isLoading || model.isRendering || model.isRefining {
                    ProgressView()
                        .tint(.white)
                        .padding(8)
                        .background(Theme.Scrim.medium, in: Circle())
                        .padding(8)
                }
                if model.hasUnsavedChanges {
                    CompareBadge(showingBefore: showingSaved)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
        }
        .frame(height: 220)
        .holdToCompare { showingSaved = $0 && model.hasUnsavedChanges }
        .accessibilityHint(Text("Hold to compare"))
    }

    private func fit(_ size: CGSize, in box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return box }
        let s = min(box.width / size.width, box.height / size.height)
        return CGSize(width: size.width * s, height: size.height * s)
    }

    private func fragments(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(model.project.frames.enumerated()), id: \.offset) { i, record in
                if let r = record.rect {
                    let selected = i == model.selected
                    Button { model.select(i) } label: {
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(selected ? Theme.accent.opacity(0.12) : .clear)
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(selected ? Theme.accent : .white.opacity(0.35), lineWidth: selected ? 3 : 1)
                            Text(verbatim: "\(i + 1)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.black)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(selected ? Theme.accent : Color(white: 0.82), in: Circle())
                                .padding(4)
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(width: CGFloat(r.width) * size.width, height: min(CGFloat(r.height), 1) * size.height)
                    .offset(x: CGFloat(r.x) * size.width, y: max(0, CGFloat(r.y)) * size.height)
                    .zIndex(selected ? 1 : 0)
                    .accessibilityLabel("Fragment \(i + 1)")
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }

    // MARK: - Frame strip

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { i, thumb in
                    let record = model.project.frames[i]
                    Button { model.select(i) } label: {
                        Group {
                            if let thumb { Image(uiImage: thumb).resizable().scaledToFill() } else { Theme.panelRaised }
                        }
                            .frame(width: 40, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6)
                                .stroke(i == model.selected ? Theme.accent : Theme.separator,
                                        lineWidth: i == model.selected ? 3 : 1))
                            .opacity(record.included ? 1 : 0.35)
                    }
                    .accessibilityLabel("Fragment \(i + 1)")
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 66)
    }

    // MARK: - Inspector

    private var inspector: some View {
        let record = model.selectedRecord
        let parameter = model.parameter
        let value = model.value(of: parameter)
        let limit = max(parameter.limit, abs(value))
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Fragment \(model.selected + 1)").font(.headline)
                Spacer()
                Group {
                    if let source = record.positionSource {
                        Text("aligned: \(source.title)")
                    } else {
                        Text("reference frame")
                    }
                }
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
            }

            Group {
                HStack(spacing: 6) {
                    ForEach(EditorModel.FragmentParameter.allCases) { parameterButton($0) }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Slider(value: Binding(get: { Double(value) },
                                              set: { model.setValue(Float($0), of: parameter) }),
                               in: Double(-limit)...Double(limit))
                            .accessibilityLabel(parameter.title)
                            .accessibilityValue(valueText(parameter))
                        Button("Reset") { model.setValue(0, of: parameter) }
                            .buttonStyle(PillButtonStyle())
                            .disabled(value == 0)
                    }
                    if parameter == .exposure {
                        let autoGain = Double((record.autoGain.x + record.autoGain.y + record.autoGain.z) / 3)
                        Text("auto \(Format.number(autoGain, 2)) · manual ×\(Format.number(Double(record.exposureGain), 2))")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondaryText)
                    }
                }

                HStack(spacing: 8) {
                    Button { model.refineSelected() } label: {
                        Group { if model.isRefining { Text("Refining…") } else { Text("Snap to neighbour") } }
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.link))
                    }
                    Button { model.resetPosition() } label: {
                        Text("Reset position")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.white)
                    }
                    .disabled(!model.selectedHasManualPosition)
                }
            }
            // An excluded fragment is not visible in the panorama, so moving it makes no sense.
            .disabled(!record.included)

            Toggle("Include in panorama", isOn: Binding(get: { record.included }, set: { _ in model.toggleIncluded() }))
            Toggle("Priority in overlap", isOn: Binding(get: { record.priority }, set: { _ in model.togglePriority() }))
        }
        .font(.subheadline)
        .tint(Theme.accent)
        .padding(16)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        // Edits are locked while saving or refining, otherwise the result would overwrite them.
        .disabled(!model.canEdit || model.isSaving || model.isRefining)
    }

    private func parameterButton(_ p: EditorModel.FragmentParameter) -> some View {
        let active = p == model.parameter
        let changed = model.value(of: p) != 0
        return Button { model.parameter = p } label: {
            VStack(spacing: 3) {
                Text(p.title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(active ? Theme.accent : Theme.secondaryText)
                Text(valueText(p))
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(changed || active ? Color.white : Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 2)
            .background(active ? Theme.panelRaised : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(active ? Theme.accent : Theme.separator, lineWidth: active ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(p.title)
        .accessibilityValue(valueText(p))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func valueText(_ p: EditorModel.FragmentParameter) -> String {
        let v = Double(model.value(of: p))
        switch p {
        case .horizontal, .vertical: return String(localized: "\(Format.signed(v)) px")
        case .roll: return Format.signed(v, 2) + "°"
        case .exposure: return "×" + Format.number(pow(2, v), 2)
        }
    }
}
