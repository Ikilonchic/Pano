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

    /// An empty name, or the project's own numbered title, brings the default title back.
    /// The list changes only once the name is on disk, so it never disagrees with it.
    func rename(_ id: UUID, to text: String) async {
        guard var project = project(id) else { return }
        let name = PanoProject.normalizedName(text)
        project.name = name == project.defaultTitle ? nil : name
        guard project.name != self.project(id)?.name else { return }
        let renamed = project
        let saved = await Task.detached(priority: .userInitiated) {
            (try? ProjectStore.saveParameters(renamed)) != nil
        }.value
        // The editor may have saved the project meanwhile: keep its result, change only the name.
        if saved, let i = projects.firstIndex(where: { $0.id == id }) { projects[i].name = renamed.name }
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
