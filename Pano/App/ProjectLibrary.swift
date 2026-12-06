import Observation
import Foundation

@Observable
final class ProjectLibrary {
    private(set) var projects: [PanoProject] = []

    func reload() {
        Task.detached(priority: .utility) { [self] in
            let list = ProjectStore.loadProjects()
            await MainActor.run { self.projects = list }
        }
    }

    func project(_ id: UUID) -> PanoProject? {
        projects.first { $0.id == id }
    }

    var nextNumber: Int { (projects.map(\.number).max() ?? 0) + 1 }

    func insert(_ project: PanoProject) {
        projects.insert(project, at: 0)
    }

    func replace(_ project: PanoProject) {
        if let i = projects.firstIndex(where: { $0.id == project.id }) {
            projects[i] = project
        }
    }

    /// Files are removed off the main thread. Only projects that were really deleted leave the list,
    /// so the list never disagrees with the disk; failures are logged by `ProjectStore`.
    func delete(_ ids: Set<UUID>) async {
        let deleted = await Task.detached(priority: .userInitiated) {
            ids.filter { (try? ProjectStore.delete($0)) != nil }
        }.value
        projects.removeAll { deleted.contains($0.id) }
    }

    func deleteAll() async {
        let succeeded = await Task.detached(priority: .userInitiated) {
            (try? ProjectStore.deleteAll()) != nil
        }.value
        if succeeded {
            projects = []
        } else {
            // Part of the folder may be gone: show what is actually left.
            reload()
        }
    }
}
