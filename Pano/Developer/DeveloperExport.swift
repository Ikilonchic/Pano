import Foundation

nonisolated struct CaptureMetadata: Codable, Sendable {
    struct Settings: Codable, Sendable {
        var overlap: Double
        var maxFrames: Int
        var fullHD: Bool
        /// Frame size name ("720p" … "4K"); absent in captures made before 2K and 4K were added.
        var resolution: String?
        var autoCapture: Bool
        var smoothingLength: Double
        var stitch: StitchOptions
    }

    var deviceModel: String
    var systemVersion: String
    var appVersion: String
    var frameCount: Int
    var sweepDegrees: Int
    var settings: Settings
    var frames: [[String: String]]
}

nonisolated enum DeveloperExport {

    private static let archivePrefix = "Pano-"

    static func writeCaptureData(projectID: UUID, metadata: CaptureMetadata, motionLog: CSVTable?) throws {
        let directory = ProjectStore.directory(for: projectID)
        try ProjectStore.makeEncoder().encode(metadata)
            .write(to: directory.appendingPathComponent(ProjectStore.captureFileName), options: .atomic)
        try motionLog?.write(to: directory.appendingPathComponent(ProjectStore.motionFileName))
    }

    /// Old archives in the temporary folder are deleted so they don't pile up.
    static func archiveAll() throws -> URL {
        let temporary = FileManager.default.temporaryDirectory
        let old = (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []
        for url in old where url.lastPathComponent.hasPrefix(archivePrefix) && url.pathExtension == "zip" {
            try? FileManager.default.removeItem(at: url)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = temporary.appendingPathComponent("\(archivePrefix)\(formatter.string(from: Date())).zip")
        try ZipWriter.archive(directory: ProjectStore.root, entryPrefix: "Projects/", to: url)
        return url
    }

    /// Thesis measurements: one row per frame pair of each project, with the automatic alignment of the
    /// pair (manual edits are not included). New columns are appended so older scripts keep working.
    static func measurements(_ projects: [PanoProject]) -> CSVTable {
        var table = CSVTable(header: ["project", "created", "frames", "width", "height", "roll_model", "alignment",
                                      "seam", "blending", "pair", "initial", "refinement", "shift_px", "roll_deg",
                                      "rms", "total_time_s", "rotation_model", "seam_alignment", "remove_ghosts"])
        let dateFormatter = ISO8601DateFormatter()
        for project in projects where project.frames.count >= 2 {
            let total = project.timings.reduce(0) { $0 + $1.seconds }
            let options = project.options
            for k in 1..<project.frames.count {
                let record = project.frames[k]
                table.append([
                    "\(project.number)", dateFormatter.string(from: project.creationDate), "\(project.frames.count)",
                    "\(project.resultWidth)", "\(project.resultHeight)",
                    options.estimateRoll ? "shift+roll" : "shift", options.alignment.rawValue,
                    options.seam.rawValue, options.blend.rawValue,
                    "\(k)-\(k + 1)", record.alignSource?.initial.rawValue ?? "",
                    record.alignSource?.refinement?.rawValue ?? "",
                    CSVTable.number(record.alignShift, digits: 2),
                    CSVTable.number(record.alignAngle.map { Double($0) * 180 / .pi }, digits: 4),
                    CSVTable.number(record.alignRMS, digits: 4),
                    CSVTable.number(total, digits: 3),
                    flag(options.rotationModel), flag(options.seamAlignment), flag(options.removeGhosts),
                ])
            }
        }
        return table
    }

    private static func flag(_ value: Bool) -> String { value ? "1" : "0" }

    static func measurementsFile(_ projects: [PanoProject]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pano-measurements.csv")
        try measurements(projects).write(to: url)
        return url
    }
}
