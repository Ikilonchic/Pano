import Foundation

nonisolated enum BenchmarkStage: String, Sendable {
    case alignment, render
}

nonisolated struct BenchmarkRow: Sendable, Identifiable {
    let id = UUID()
    let stage: BenchmarkStage
    /// Alignment method rawValue, or "seam+blend".
    let method: String
    let seconds: Double
    let rms: Double?
}

nonisolated enum BenchmarkStep: Sendable {
    case alignment(AlignmentMethod)
    case render(SeamMethod, BlendMethod)
}

/// Developer mode: times every alignment method and every seam + blend combination on the same frames
/// and writes methods.csv to the project folder.
nonisolated enum DeviceBenchmark {

    static func run(_ project: PanoProject, progress: @escaping @Sendable (BenchmarkStep) -> Void) throws -> [BenchmarkRow] {
        let images = try ProjectStore.loadFrames(project)
        let frames = zip(images, project.frames).map {
            CapturedFrame(image: $0, focalLength: project.focalLength, yaw: $1.yaw)
        }
        var rows: [BenchmarkRow] = []
        var base = project.options
        base.alignment = .gaussNewton

        // Alignment: full analysis per method.
        var reference: AnalysisResult?
        for method in AlignmentMethod.allCases {
            progress(.alignment(method))
            var options = base
            options.alignment = method
            let start = DispatchTime.now().uptimeNanoseconds
            let analysis = try PanoramaStitcher.analyze(frames: frames, options: options) { _, _ in }
            let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
            let rmsValues = analysis.pairs.compactMap(\.rms)
            let rms = rmsValues.isEmpty ? nil : Double(rmsValues.reduce(0, +) / Float(rmsValues.count))
            rows.append(BenchmarkRow(stage: .alignment, method: method.rawValue, seconds: seconds, rms: rms))
            if method == .gaussNewton { reference = analysis }
        }

        // Seams and blending on the same Gauss–Newton alignment, without manual edits.
        guard let analysis = reference else { return rows }
        let layouts = FrameRecord.makeRecords(from: analysis, yaws: project.frames.map(\.yaw)).map(\.layout)
        for seam in SeamMethod.allCases {
            for blend in BlendMethod.allCases {
                progress(.render(seam, blend))
                var options = base
                options.seam = seam
                options.blend = blend
                let start = DispatchTime.now().uptimeNanoseconds
                _ = try PanoramaStitcher.render(frames: analysis.warped, layouts: layouts, shear: analysis.shear,
                                                lambda: project.lambda, scale: 1, detail: project.detail,
                                                options: options)
                let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
                rows.append(BenchmarkRow(stage: .render, method: "\(seam.rawValue)+\(blend.rawValue)",
                                         seconds: seconds, rms: nil))
            }
        }

        var table = CSVTable(header: ["stage", "method", "seconds", "rms"])
        for row in rows {
            table.append([row.stage.rawValue, row.method, CSVTable.number(row.seconds, digits: 3),
                          CSVTable.number(row.rms, digits: 4)])
        }
        try table.write(to: ProjectStore.directory(for: project.id).appendingPathComponent(ProjectStore.methodsFileName))
        return rows
    }
}
