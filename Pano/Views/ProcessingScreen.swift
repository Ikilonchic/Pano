import SwiftUI

struct ProcessingScreen: View {
    let progress: ProcessingProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Stitching panorama")
                    .font(.title.bold())
                Text(progress.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
            }

            Group {
                if let preview = progress.preview {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    HStack(spacing: 4) {
                        ForEach(Array(progress.thumbnails.enumerated()), id: \.offset) { _, thumb in
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                                .frame(maxWidth: .infinity)
                                .frame(height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            }
            .accessibilityHidden(true)

            ProgressView(value: progress.fraction)
                .tint(Theme.accent)

            VStack(spacing: 2) {
                ForEach(StitchStage.allCases, id: \.self) { stage in
                    StageRow(stage: stage, state: progress.stages[stage] ?? .pending)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
    }
}

private struct StageRow: View {
    let stage: StitchStage
    let state: StageState

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(dotColor)
                switch state {
                case .pending: EmptyView()
                case .active: Circle().fill(.black).frame(width: 6, height: 6)
                case .done: Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.black)
                }
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(stage.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(titleColor)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(isActive ? Theme.panel : .clear, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityValue(stateDescription)
    }

    private var isActive: Bool { if case .active = state { return true }; return false }

    private var detail: String {
        switch state {
        case .pending: return ""
        case .active(let d), .done(let d): return d.text
        }
    }

    private var dotColor: Color {
        switch state {
        case .pending: return Theme.inactive
        case .active: return Theme.accent
        case .done: return Theme.success
        }
    }

    private var titleColor: Color {
        switch state {
        case .pending: return Theme.inactiveText
        case .active: return Theme.accent
        case .done: return .white
        }
    }

    private var stateDescription: Text {
        switch state {
        case .pending: return Text("pending")
        case .active: return Text("in progress")
        case .done: return Text("done")
        }
    }
}
