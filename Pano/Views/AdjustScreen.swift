import SwiftUI

struct AdjustScreen: View {
    @Bindable var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var showingBefore = false
    @ScaledMetric(relativeTo: .caption2) private var badgeSize: CGFloat = 16
    @ScaledMetric(relativeTo: .caption2) private var toolLabelWidth: CGFloat = 68

    private var tool: AdjustmentTool { model.adjustTool }
    private var value: Float { model.adjustmentValue(tool) }

    var body: some View {
        VStack(spacing: 14) {
            preview
            targetStrip

            VStack(spacing: 4) {
                Text(tool.title)
                    .textCase(.uppercase)
                    .font(.footnote.weight(.bold))
                    .tracking(0.4)
                    .foregroundStyle(Theme.secondaryText)
                Text(verbatim: Format.signedInteger(Int(value)))
                    .font(.title.bold())
                    .monospacedDigit()
                    .foregroundStyle(value == 0 ? Theme.secondaryText : Color.white)
            }

            HStack(spacing: 12) {
                Slider(value: Binding(get: { Double(value) },
                                      set: { model.setAdjustment(tool, Float($0.rounded())) }),
                       in: tool == .auto ? 0...100 : -100...100)
                    .tint(.white)
                    .accessibilityLabel(tool.title)
                Button("Reset") { model.setAdjustment(tool, 0) }
                    .buttonStyle(PillButtonStyle())
            }
            .padding(.horizontal, 24)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(AdjustmentTool.allCases) { t in toolButton(t) }
                }
                .padding(.horizontal, 12)
            }

            Text("Changes are stored as project settings; the source frames are not modified")
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Adjust")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            EditorBarButtons {
                model.cancelAdjusting()
                dismiss()
            } done: {
                model.finishAdjusting()
                dismiss()
            }
        }
    }

    // MARK: - Adjustment target

    private var targetStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                targetButton(selected: model.adjustScope == .panorama,
                             adjusted: !model.project.adjustments.isIdentity,
                             label: Text("Panorama")) {
                    model.selectAdjustTarget(fragment: nil)
                } content: {
                    Image(systemName: "pano").font(.title3)
                }
                ForEach(Array(model.project.frames.enumerated()), id: \.offset) { index, record in
                    targetButton(selected: model.adjustScope == .fragment && model.selected == index,
                                 adjusted: !record.adjustments.isIdentity,
                                 label: Text("Fragment \(index + 1)")) {
                        model.selectAdjustTarget(fragment: index)
                    } content: {
                        ZStack(alignment: .topLeading) {
                            if index < model.thumbnails.count, let thumb = model.thumbnails[index] {
                                Theme.panelRaised.overlay { Image(uiImage: thumb).resizable().scaledToFill() }.clipped()
                            } else {
                                Theme.panelRaised
                            }
                            Text(verbatim: "\(index + 1)")
                                .font(.caption2.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.black)
                                .padding(.horizontal, 3)
                                .frame(minWidth: badgeSize, minHeight: badgeSize)
                                .background(Color.white.opacity(0.85), in: Capsule())
                                .padding(3)
                        }
                    }
                    .disabled(!record.included)
                    .opacity(record.included ? 1 : 0.35)
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: 68)
    }

    private func targetButton<Content: View>(selected: Bool, adjusted: Bool, label: Text,
                                             action: @escaping () -> Void,
                                             @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
                .frame(width: 44, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .stroke(selected ? Theme.accent : Theme.separator, lineWidth: selected ? 3 : 1))
                .overlay(alignment: .bottomTrailing) {
                    if adjusted {
                        Circle().fill(Theme.accent).frame(width: 8, height: 8).padding(4)
                    }
                }
                .foregroundStyle(.white)
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var preview: some View {
        ZStack(alignment: .bottomTrailing) {
            Theme.canvas
            if let image = showingBefore ? model.imageBeforeAdjustments : model.previewImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if model.isRendering {
                    ProgressView().tint(.white)
                }
                Spacer()
                CompareBadge(showingBefore: showingBefore)
            }
            .padding(10)
        }
        // Takes whatever height the controls leave, so there is no empty band under it.
        .frame(minHeight: 140, maxHeight: .infinity)
        .holdToCompare { showingBefore = $0 }
        .accessibilityHint(Text("Hold to compare"))
    }

    private func toolButton(_ t: AdjustmentTool) -> some View {
        let v = model.adjustmentValue(t)
        let active = t == tool
        let enabled = model.adjustScope == .panorama || t.allowsFragmentScope
        return Button {
            model.selectAdjustTool(t)
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .stroke(active ? Theme.accent : (v != 0 ? Color.white : Theme.inactive),
                                lineWidth: active || v != 0 ? 2 : 1)
                    if v != 0 {
                        Text(verbatim: Format.signedInteger(Int(v)))
                            .font(.footnote.weight(.bold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.6)
                    } else {
                        Image(systemName: t.symbol).font(.body)
                    }
                }
                .frame(width: 48, height: 48)
                Text(t.title)
                    .font(.caption2)
                    .fontWeight(active ? .semibold : .regular)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(width: toolLabelWidth)
            }
            .foregroundStyle(.white)
            .opacity(enabled ? 1 : 0.4)
        }
        .accessibilityLabel(t.title)
        .accessibilityValue(Text(verbatim: Format.signedInteger(Int(v))))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
