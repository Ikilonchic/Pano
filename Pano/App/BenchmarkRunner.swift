import Foundation
import Observation

/// Runs the developer method comparison for one project and holds what the technical data screen shows.
@Observable
final class BenchmarkRunner {
    private(set) var rows: [BenchmarkRow] = []
    private(set) var isRunning = false
    /// Title of the step being timed.
    private(set) var status = ""
    private(set) var errorText: String?

    func run(_ project: PanoProject) {
        guard !isRunning else { return }
        isRunning = true
        errorText = nil
        rows = []
        Task.detached(priority: .userInitiated) { [self] in
            do {
                let rows = try DeviceBenchmark.run(project) { step in
                    Task { @MainActor in self.status = step.title }
                }
                await MainActor.run {
                    self.rows = rows
                    self.isRunning = false
                }
            } catch {
                await MainActor.run {
                    self.errorText = error.localizedDescription
                    self.isRunning = false
                }
            }
        }
    }
}
