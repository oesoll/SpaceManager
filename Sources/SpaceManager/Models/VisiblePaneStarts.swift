import Foundation

/// Limit bursts through the first usable frame. A silent SSH viewer keeps
/// waiting for its own frame, but releases capacity for other visible panes.
@MainActor
final class VisiblePaneStarts {
    static let shared = VisiblePaneStarts()
    private struct Request {
        let id: UUID
        let host: String
        let start: () -> Void
    }
    private var waiting: [Request] = []
    private var starting: [UUID: (host: String, expiry: DispatchWorkItem)] = [:]
    private var scheduled = false
    private let setupTimeout: TimeInterval

    init(setupTimeout: TimeInterval = 3) {
        self.setupTimeout = setupTimeout
    }

    func enqueue(_ id: UUID, host: String, start: @escaping () -> Void) {
        let request = Request(id: id, host: host, start: start)
        if let i = waiting.firstIndex(where: { $0.id == id }) {
            waiting[i] = request
        } else {
            waiting.append(request)
        }
        schedule()
    }

    func finish(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        starting.removeValue(forKey: id)?.expiry.cancel()
        schedule()
    }

    private func schedule() {
        guard !scheduled, !waiting.isEmpty else { return }
        scheduled = true
        DispatchQueue.main.async {
            self.scheduled = false
            guard self.starting.count < 8, let i = self.waiting.firstIndex(where: { request in
                self.starting.values.filter { $0.host == request.host }.count < 4
            }) else { return }
            let request = self.waiting.remove(at: i)
            let id = request.id
            let expiry = DispatchWorkItem { [weak self = self] in self?.finish(id) }
            self.starting[id] = (request.host, expiry)
            DispatchQueue.main.asyncAfter(deadline: .now() + self.setupTimeout, execute: expiry)
            request.start()
            self.schedule()
        }
    }
}
