import Foundation
import ZDraftCore

/// A reversible preview. No intermediate selection enters the draft, clipboard or undo history.
struct PolishReviewSession: Identifiable {
    struct Row: Identifiable {
        let item: PolishReview.Item
        var id: Int { item.id }
        var selection: String?
        var custom = ""
        var remember = false
        var value: String { selection ?? custom.trimmingCharacters(in: .whitespacesAndNewlines) }
        var changed: Bool { value != item.original }
        var valid: Bool { item.accepts(value) }
    }

    let review: PolishReview
    var id: UUID { review.id }
    var rows: [Row]
    var warning: String?

    init(_ review: PolishReview) {
        self.review = review
        rows = review.items.map { Row(item: $0, selection: $0.original) }
    }

    func additions(to vocabulary: [PolishVocabularyEntry]) -> [PolishVocabularyEntry]? {
        let additions = rows.filter { $0.remember && $0.changed && !$0.item.isPunctuation }.map {
            PolishVocabularyEntry(term: $0.value, aliases: [$0.item.original])
        }
        let updated = PolishVocabularyEntry.sanitized(vocabulary + additions)
        for entry in additions {
            guard let stored = updated.first(where: {
                PolishVocabularyEntry.normalizedKey($0.term) == PolishVocabularyEntry.normalizedKey(entry.term)
            }), entry.aliases.allSatisfy({ alias in
                stored.aliases.contains { PolishVocabularyEntry.normalizedKey($0) == PolishVocabularyEntry.normalizedKey(alias) }
            }) else { return nil }
        }
        return updated
    }
}
