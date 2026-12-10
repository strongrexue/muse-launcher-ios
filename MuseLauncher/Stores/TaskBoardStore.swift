import Foundation

/// In-memory task board fed by task-probe events from every account.
/// Events are posted from the main actor (see WebViewPool.onTaskEvent),
/// so main-actor isolation keeps published cards safe without locking.
@MainActor
final class TaskBoardStore: ObservableObject {
    enum Status: String {
        case running, review, done
    }

    struct Card: Identifiable {
        let id: String              // "\(accountID.uuidString)|\(normalizedURL)"
        let accountID: UUID
        let url: String
        var title: String
        var summary: String
        var status: Status
        var updatedAt: Date
    }

    @Published private(set) var cards: [Card] = []
    @Published private(set) var lastUpdatedAt: Date?

    func apply(accountID: UUID, event: TaskProbe.ParsedTaskEvent) {
        let normalizedURL = TaskProbe.normalizeChatUrl(event.url)
        guard !normalizedURL.isEmpty else { return }

        let id = "\(accountID.uuidString)|\(normalizedURL)"
        let now = Date()

        if let index = cards.firstIndex(where: { $0.id == id }) {
            var card = cards[index]
            switch event.type {
            case "started":
                card.status = .running
                card.title = event.title
                card.summary = event.summary
            case "progress":
                // Keep the current status: a review/done chat can stream updates.
                card.summary = event.summary
            case "review":
                card.status = .review
                card.summary = event.summary
            case "completed":
                card.status = .done
                card.summary = event.summary
            default:
                card.summary = event.summary
            }
            card.updatedAt = now
            cards[index] = card
        } else {
            let status: Status
            switch event.type {
            case "review": status = .review
            case "completed": status = .done
            default: status = .running   // started / progress / unknown
            }
            cards.append(Card(
                id: id,
                accountID: accountID,
                url: normalizedURL,
                title: event.title,
                summary: event.summary,
                status: status,
                updatedAt: now
            ))
        }

        cards.sort { $0.updatedAt > $1.updatedAt }
        lastUpdatedAt = now
    }

    func remove(_ cardID: String) {
        cards.removeAll { $0.id == cardID }
    }

    func clear(accountID: UUID) {
        cards.removeAll { $0.accountID == accountID }
    }
}
