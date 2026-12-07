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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption2) private var badgeSize: CGFloat = 18

    /// At accessibility text sizes controls that sit side by side go one under another.
    private var stacked: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        VStack(spacing: 0) {
            preview
            ScrollView {
                VStack(spacing: 14) {
                    adaptiveStack(spacing: 8) {
                        Picker("Mode", selection: $model.mode) {
                            ForEach(EditorModel.Mode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        Button {
                            model.beginAdjusting()
                            showAdjust = true
                        } label: {
                            Label("Adjust", systemImage: "slider.horizontal.3")
                                .frame(maxWidth: stacked ? .infinity : nil)
                        }
                        .buttonStyle(PillButtonStyle())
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
            EditorBarButtons(doneDisabled: model.isSaving) {
                if model.hasUnsavedChanges { confirmCancel = true } else { close() }
            } done: {
                if model.hasUnsavedChanges { model.save(completion: close) } else { close() }
            }
        }
        .confirmationDialog("Discard all changes in the editor?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { close() }
            Button("Keep editing", role: .cancel) {}
        }
        // The message itself is the title: it says what didn't work, a generic heading would not.
        .alert(Text(verbatim: model.message ?? ""),
               isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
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

    /// A row at ordinary text sizes, a column at accessibility ones.
    private func adaptiveStack<Content: View>(spacing: CGFloat, alignment: HorizontalAlignment = .center,
                                              @ViewBuilder content: () -> Content) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: alignment, spacing: spacing))
                             : AnyLayout(HStackLayout(spacing: spacing))
        return layout { content() }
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
                                .monospacedDigit()
                                .foregroundStyle(.black)
                                .padding(.horizontal, 4)
                                .frame(minWidth: badgeSize, minHeight: badgeSize)
                                .background(selected ? Theme.accent : Color(white: 0.82), in: Capsule())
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
                            .frame(width: 44, height: 64)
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
        .frame(height: 70)
    }

    // MARK: - Inspector

    private var inspector: some View {
        let record = model.selectedRecord
        let parameter = model.parameter
        let value = model.value(of: parameter)
        let limit = max(parameter.limit, abs(value))
        return VStack(alignment: .leading, spacing: 14) {
            adaptiveStack(spacing: 4, alignment: .leading) {
                Text("Fragment \(model.selected + 1)").font(.headline)
                if !stacked { Spacer() }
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
                // Two by two; one column when the text is too large for a pair of tiles.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: stacked ? 1 : 2),
                          spacing: 8) {
                    ForEach(EditorModel.FragmentParameter.allCases) { parameterButton($0) }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Slider(value: Binding(get: { Double(value) },
                                              set: { model.setValue(Float($0), of: parameter) }),
                               in: Double(-limit)...Double(limit))
                            .tint(.white)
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

                adaptiveStack(spacing: 8) {
                    Button { model.refineSelected() } label: {
                        positionButtonLabel(model.isRefining ? "Refining…" : "Snap to neighbour")
                    }
                    Button { model.resetPosition() } label: {
                        positionButtonLabel("Reset position")
                    }
                    .disabled(!model.selectedHasManualPosition)
                }
                .buttonStyle(.plain)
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

    private func positionButtonLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }

    /// Name on the left, value on the right; the selected tile has the brand-coloured border.
    private func parameterButton(_ p: EditorModel.FragmentParameter) -> some View {
        let active = p == model.parameter
        let changed = model.value(of: p) != 0
        let name = Text(p.title)
            .font(.footnote)
            .foregroundStyle(active ? Color.white : Theme.secondaryText)
        let value = Text(valueText(p))
            .font(.footnote.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(changed || active ? Color.white : Theme.secondaryText)
        return Button { model.parameter = p } label: {
            // When a long name and its value don't fit on one line, the value goes under the name.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    name.lineLimit(1)
                    Spacer(minLength: 0)
                    value.lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    name
                    value
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(active ? Theme.panelRaised : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(active ? Theme.accent : Theme.separator, lineWidth: active ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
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
