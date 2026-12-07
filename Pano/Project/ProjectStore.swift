// On-disk layout, Documents/Projects/<id>/:
//   project.json             project parameters
//   frames/NN.png            lossless source frames
//   result.jpg, thumb.jpg    panorama and thumbnail
//   export.heic/export.png   export copy, created when the panorama is shared
//   capture.json, motion.csv, methods.csv   developer mode only
// A new project is written to a staging folder and moved into Projects in one step,
// so a failure mid-write leaves no partial project.

import Foundation
import os

nonisolated enum ProjectStore {

    static let thumbnailHeight = 240
    static let projectFileName = "project.json"
    static let resultFileName = "result.jpg"
    static let thumbnailFileName = "thumb.jpg"
    /// Written in developer mode: camera parameters, gyroscope log and the method comparison.
    static let captureFileName = "capture.json"
    static let motionFileName = "motion.csv"
    static let methodsFileName = "methods.csv"
    private static let incompletePrefix = ".creating-"
    private static let pendingSavePrefix = ".saving-"
    private static let logger = Logger(subsystem: "Pano", category: "ProjectStore")

    static var root: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Projects", isDirectory: true)
    }

    static func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    static func projectFileURL(for id: UUID) -> URL { directory(for: id).appendingPathComponent(projectFileName) }
    static func resultURL(for id: UUID) -> URL { directory(for: id).appendingPathComponent(resultFileName) }
    static func thumbnailURL(for id: UUID) -> URL { directory(for: id).appendingPathComponent(thumbnailFileName) }
    static func frameURL(for id: UUID, fileName: String) -> URL {
        framesDirectory(in: directory(for: id)).appendingPathComponent(fileName)
    }

    private static func framesDirectory(in projectDirectory: URL) -> URL {
        projectDirectory.appendingPathComponent("frames", isDirectory: true)
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: - Projects

    /// A project is created in two steps so that the captured frames can be written, and released from memory,
    /// before the panorama is rendered: `beginCreating` saves the frames to a staging folder, `finishCreating`
    /// adds the result and moves the folder into place. A project left unfinished is removed by
    /// `discardUnfinished` or, after a crash, on the next launch.
    static func beginCreating(_ project: PanoProject, frames: [RGBAImage]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = stagingDirectory(for: project.id)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        guard !frames.isEmpty else { return }
        do {
            let framesDir = framesDirectory(in: staging)
            try fm.createDirectory(at: framesDir, withIntermediateDirectories: true)
            // Encoding is the slow part, so frames are written in parallel.
            let failures = LockedArray<Error>(count: frames.count)
            DispatchQueue.concurrentPerform(iterations: frames.count) { i in
                do {
                    try ImageFile.write(frames[i], to: framesDir.appendingPathComponent(project.frames[i].fileName),
                                        format: .png)
                } catch {
                    failures[i] = error
                }
            }
            if let failure = (0..<frames.count).compactMap({ failures[$0] }).first { throw failure }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    static func finishCreating(_ project: PanoProject, result: RGBAImage) throws {
        let fm = FileManager.default
        let staging = stagingDirectory(for: project.id)
        do {
            for file in try resultFiles(project, result: result) {
                try file.data.write(to: staging.appendingPathComponent(file.name))
            }
            try fm.moveItem(at: staging, to: directory(for: project.id))
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    static func discardUnfinished(_ id: UUID) {
        try? FileManager.default.removeItem(at: stagingDirectory(for: id))
    }

    private static func stagingDirectory(for id: UUID) -> URL {
        root.appendingPathComponent(incompletePrefix + id.uuidString, isDirectory: true)
    }

    /// Saves an edited project with its re-rendered panorama. Everything is encoded first, written under
    /// temporary names and only then renamed over the old files, project.json last, so a failed or
    /// interrupted save doesn't leave a new image with the old parameters.
    static func saveEdited(_ project: PanoProject, result: RGBAImage) throws {
        let fm = FileManager.default
        let directory = directory(for: project.id)
        let files = try resultFiles(project, result: result)
        let pending = files.map { directory.appendingPathComponent(pendingSavePrefix + $0.name) }
        do {
            for (file, url) in zip(files, pending) { try file.data.write(to: url) }
            for (file, url) in zip(files, pending) {
                let destination = directory.appendingPathComponent(file.name)
                if fm.fileExists(atPath: destination.path) {
                    _ = try fm.replaceItemAt(destination, withItemAt: url)
                } else {
                    try fm.moveItem(at: url, to: destination)
                }
            }
        } catch {
            for url in pending { try? fm.removeItem(at: url) }
            throw error
        }
    }

    /// Rewrites project.json only: for changes that leave the panorama as it is, such as a new name.
    static func saveParameters(_ project: PanoProject) throws {
        try makeEncoder().encode(project).write(to: projectFileURL(for: project.id), options: .atomic)
    }

    /// Panorama, thumbnail and project.json, in the order they are written.
    private static func resultFiles(_ project: PanoProject, result: RGBAImage) throws -> [(name: String, data: Data)] {
        let thumbnail = ImageOps.resized(result, height: thumbnailHeight)
        return [
            (resultFileName, try ImageFile.encode(result, format: .jpeg, quality: ImageFile.resultQuality)),
            (thumbnailFileName, try ImageFile.encode(thumbnail, format: .jpeg, quality: ImageFile.thumbnailQuality)),
            (projectFileName, try makeEncoder().encode(project)),
        ]
    }

    /// Newest first. Leftovers of unfinished writes are deleted; unreadable projects stay on disk
    /// and are logged.
    static func loadProjects() -> [PanoProject] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        let decoder = makeDecoder()
        var projects: [PanoProject] = []
        for entry in entries {
            if entry.lastPathComponent.hasPrefix(incompletePrefix) {
                try? fm.removeItem(at: entry)
                continue
            }
            let file = entry.appendingPathComponent(projectFileName)
            guard let data = try? Data(contentsOf: file) else { continue }
            do {
                projects.append(try decoder.decode(PanoProject.self, from: data))
            } catch {
                logger.error("Cannot read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return projects.sorted { $0.creationDate > $1.creationDate }
    }

    static func loadFrames(_ project: PanoProject) throws -> [RGBAImage] {
        try project.frames.map { try ImageFile.read(frameURL(for: project.id, fileName: $0.fileName)) }
    }

    /// A folder that is already gone counts as deleted.
    static func delete(_ id: UUID) throws {
        let directory = directory(for: id)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            logger.error("Cannot delete \(id.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    static func deleteAll() throws {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        do {
            try FileManager.default.removeItem(at: root)
        } catch {
            logger.error("Cannot delete all projects: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    /// Total size of all projects, in bytes.
    static func totalSize() -> Int64 {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    // MARK: - Export

    static func exportURLs(_ project: PanoProject) -> [URL] {
        let directory = directory(for: project.id)
        let frames = project.framesSaved ? project.frames.map { frameURL(for: project.id, fileName: $0.fileName) } : []
        let extras = [captureFileName, motionFileName, methodsFileName]
            .map { directory.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        return [projectFileURL(for: project.id), resultURL(for: project.id)] + frames + extras
    }

    /// JPEG is the stored result; HEIC and PNG are created from it on first request and recreated
    /// when the result is newer. Slow: call off the main thread, when the file is actually needed.
    static func exportFile(_ project: PanoProject, format: ExportFormat) throws -> URL {
        let source = resultURL(for: project.id)
        guard format != .jpeg else { return source }
        let url = directory(for: project.id).appendingPathComponent("export.\(format.fileExtension)")
        if modificationDate(url) < modificationDate(source) {
            let quality = format == .heic ? ImageFile.heicQuality : ImageFile.resultQuality
            try ImageFile.write(try ImageFile.read(source), to: url, format: format, quality: quality)
        }
        return url
    }

    private static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
