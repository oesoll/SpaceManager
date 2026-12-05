import Foundation

/// A slot covers setup through the first usable frame, not the lifetime of the
/// terminal. An unreachable host must not keep panes on another host waiting.
@MainActor
final class VisiblePaneStarts {
    static let shared = VisiblePaneStarts()
    private struct Request {
        let id: UUID
        let host: String
        let start: () -> Void
    }
    private var waiting: [Request] = []
    private var starting: [UUID: String] = [:]
    private var scheduled = false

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
        starting[id] = nil
        schedule()
    }

    private func schedule() {
        guard !scheduled, !waiting.isEmpty else { return }
        scheduled = true
        DispatchQueue.main.async {
            self.scheduled = false
            guard self.starting.count < 8, let i = self.waiting.firstIndex(where: { request in
                self.starting.values.filter { $0 == request.host }.count < 4
            }) else { return }
            let request = self.waiting.remove(at: i)
            self.starting[request.id] = request.host
            request.start()
            self.schedule()
        }
    }
}
