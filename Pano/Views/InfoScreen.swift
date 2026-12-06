import SwiftUI

struct InfoScreen: View {
    let project: PanoProject
    var developerMode = false
    @Environment(\.dismiss) private var dismiss
    @State private var benchmark = BenchmarkRunner()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(summary, id: \.0) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.0).font(.caption).foregroundStyle(Theme.secondaryText)
                                Text(item.1).font(.callout.weight(.semibold)).monospacedDigit()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityElement(children: .combine)
                        }
                    }

                    section("Pairwise alignment") {
                        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 0) {
                            GridRow {
                                Text("Pair"); Text("Method")
                                Text("Shift, px").gridColumnAlignment(.trailing)
                                Text("Roll").gridColumnAlignment(.trailing)
                                Text("RMS").gridColumnAlignment(.trailing)
                            }
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .padding(.vertical, 8)
                            ForEach(1..<max(project.frames.count, 1), id: \.self) { k in
                                let r = project.frames[k]
                                Divider().gridCellUnsizedAxes(.horizontal)
                                GridRow {
                                    Text(verbatim: "\(k)–\(k + 1)")
                                    Text(verbatim: r.alignSource?.title ?? "—")
                                    Text(verbatim: r.alignShift.map { Format.number(Double($0)) } ?? "—")
                                    Text(verbatim: r.alignAngle.map { Format.signed(Double($0) * 180 / .pi, 2) + "°" } ?? "—")
                                    Text(verbatim: r.alignRMS.map { Format.number(Double($0), 3) } ?? "—")
                                }
                                .font(.caption)
                                .monospacedDigit()
                                .padding(.vertical, 8)
                            }
                        }
                        .padding(.horizontal, 12)
                    }

                    section("Stage times") {
                        VStack(spacing: 0) {
                            ForEach(Array(project.timings.enumerated()), id: \.offset) { _, timing in
                                timeRow(Text(timing.stage.title), timing.seconds)
                            }
                            timeRow(Text("Total"), project.timings.reduce(0) { $0 + $1.seconds }, bold: true)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 4)
                    }

                    if developerMode && project.canEdit {
                        section("Method comparison") {
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    benchmark.run(project)
                                } label: {
                                    HStack {
                                        Text(benchmark.isRunning ? benchmark.status : String(localized: "Compare methods on this project"))
                                        if benchmark.isRunning { Spacer(); ProgressView() }
                                    }
                                }
                                .disabled(benchmark.isRunning)
                                if let error = benchmark.errorText {
                                    Text(error).font(.footnote).foregroundStyle(Theme.danger)
                                }
                                ForEach(benchmark.rows) { row in
                                    HStack {
                                        Text(verbatim: row.method)
                                        Spacer()
                                        if let rms = row.rms {
                                            Text(verbatim: "RMS \(Format.number(rms, 4))").foregroundStyle(Theme.secondaryText)
                                        }
                                        Text("\(Format.number(row.seconds, 2)) s").monospacedDigit()
                                    }
                                    .font(.caption)
                                }
                                if !benchmark.rows.isEmpty {
                                    Text("Results are saved to methods.csv in the project folder.")
                                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                                }
                            }
                            .padding(12)
                        }
                    }

                    ShareLink(items: ProjectStore.exportURLs(project)) {
                        Text("Export project (frames + JSON)")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(16)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Technical data")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large])
    }

    private var summary: [(String, String)] {
        let gains = project.frames.filter(\.included).map {
            Double(($0.autoGain.x + $0.autoGain.y + $0.autoGain.z) / 3 * $0.exposureGain)
        }
        let tilt = atan(Double(project.shear)) * 180 / .pi
        return [
            (String(localized: "Frames"), "\(project.includedCount) · \(project.frameWidth)×\(project.frameHeight)"),
            (String(localized: "Size"), "\(project.resultWidth)×\(project.resultHeight)"),
            (String(localized: "Focal length"), String(localized: "\(String(Int(project.focalLength.rounded()))) px")),
            (String(localized: "Coverage"), "\(Int(project.sweepDegrees))°"),
            (String(localized: "Horizon tilt"), "\(Format.signed(tilt))°"),
            (String(localized: "Exposure gains"), gains.isEmpty ? "—"
                : "\(Format.number(gains.min() ?? 1, 2)) – \(Format.number(gains.max() ?? 1, 2))"),
        ]
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .textCase(.uppercase)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityAddTraits(.isHeader)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func timeRow(_ name: Text, _ seconds: Double, bold: Bool = false) -> some View {
        HStack {
            name
            Spacer()
            Text("\(Format.number(seconds, 2)) s").monospacedDigit()
        }
        .font(.footnote.weight(bold ? .semibold : .regular))
        .padding(.vertical, 6)
    }
}
