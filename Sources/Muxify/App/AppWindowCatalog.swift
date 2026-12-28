import Foundation

/// An App Window's identity, which its window controller keeps for its life; Environment names resolve against live Config.
struct AppWindowRequest: Codable, Hashable, Identifiable {
    let id: UUID
    var environmentName: String?
    /// Its show switches (ADR 0149). Nil in the restore state of a version whose App Windows shared them.
    var shown: ShownEnvironmentNames?

    init(id: UUID = UUID(), environmentName: String? = nil, shown: ShownEnvironmentNames? = nil) {
        self.id = id
        self.environmentName = environmentName
        self.shown = shown
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Reserves destinations before their native windows appear, so repeated
/// Environment clicks cannot start duplicate connections during opening.
struct AppWindowCatalog {
    private(set) var requests: [AppWindowRequest] = []
    private(set) var focusedID: UUID?

    mutating func register(_ request: AppWindowRequest) {
        guard !requests.contains(where: { $0.id == request.id }) else { return }
        requests.append(request)
    }

    func request(_ id: UUID) -> AppWindowRequest? { requests.first { $0.id == id } }

    func window(forEnvironment name: String?) -> AppWindowRequest? {
        if let focused = requests.first(where: { $0.id == focusedID && $0.environmentName == name }) { return focused }
        return requests.last(where: { $0.environmentName == name })
    }

    mutating func focus(_ id: UUID) {
        guard requests.contains(where: { $0.id == id }) else { return }
        focusedID = id
    }

    mutating func updateEnvironment(_ id: UUID, name: String?) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
        requests[index].environmentName = name
    }

    mutating func updateShown(_ id: UUID, _ shown: ShownEnvironmentNames) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
        requests[index].shown = shown
    }

    mutating func close(_ id: UUID) {
        requests.removeAll { $0.id == id }
        if focusedID == id { focusedID = nil }
    }
}
