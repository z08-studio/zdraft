import Foundation
import Combine

/// Session-local expansion survives navigation independently of text-editor lifetime.
@MainActor
final class DraftExpansionState: ObservableObject {
    @Published var messageIDs: Set<UUID> = []
    private(set) var sessionID: UUID?
    private var sessions: [UUID: Set<UUID>] = [:]

    func restore(sessionID next: UUID?, selectedID: UUID?, visibleIDs: Set<UUID>) {
        guard sessionID != next else { return }
        if let previous = sessionID { sessions[previous] = messageIDs }
        messageIDs = (next.flatMap { sessions[$0] } ?? Set([selectedID].compactMap { $0 }))
            .intersection(visibleIDs)
        sessionID = next
    }

    func reconcile(sessionID: UUID?, visibleIDs: Set<UUID>, sessionIDs: Set<UUID>) {
        guard self.sessionID == sessionID else { return }
        messageIDs.formIntersection(visibleIDs)
        sessions = sessions.filter { sessionIDs.contains($0.key) }
    }

    func toggleAll(visibleIDs: Set<UUID>, selectedID: UUID?) {
        if visibleIDs.isSubset(of: messageIDs) {
            messageIDs = Set([selectedID].compactMap { $0 })
        } else {
            messageIDs.formUnion(visibleIDs)
        }
    }
}
