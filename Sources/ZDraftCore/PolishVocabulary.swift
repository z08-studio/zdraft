import Foundation

public struct PolishVocabularyEntry: Codable, Equatable, Identifiable, Sendable {
    public static let maximumEntryCount = 100
    public static let maximumTermLength = 120
    public static let maximumAliasCount = 12

    public var id: UUID
    public var term: String
    public var aliases: [String]
    public var note: String

    public init(
        id: UUID = UUID(),
        term: String,
        aliases: [String] = [],
        note: String = ""
    ) {
        self.id = id
        let trimmedTerm = String(
            term.trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(Self.maximumTermLength)
        )
        self.term = trimmedTerm
        let termKey = Self.normalizedKey(trimmedTerm)
        var seen = Set<String>()
        self.aliases = aliases
            .map {
                String(
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                        .prefix(Self.maximumTermLength)
                )
            }
            .filter { alias in
                let key = Self.normalizedKey(alias)
                return !key.isEmpty && key != termKey && seen.insert(key).inserted
            }
            .prefix(Self.maximumAliasCount)
            .map { $0 }
        self.note = String(
            note.trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(Self.maximumTermLength)
        )
    }

    public var formattedAliases: String {
        aliases.joined(separator: ", ")
    }

    public static func parseAliases(_ raw: String) -> [String] {
        raw.components(separatedBy: CharacterSet(charactersIn: ",，;；\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public static func normalizedKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
    }

    public static func sanitized(
        _ entries: [PolishVocabularyEntry],
        limit: Int = maximumEntryCount
    ) -> [PolishVocabularyEntry] {
        var merged: [PolishVocabularyEntry] = []
        var indexByKey: [String: Int] = [:]

        for entry in entries {
            let normalized = PolishVocabularyEntry(
                id: entry.id,
                term: entry.term,
                aliases: entry.aliases,
                note: entry.note
            )
            let key = normalizedKey(normalized.term)
            guard !key.isEmpty else { continue }
            if let existingIndex = indexByKey[key] {
                var existing = merged[existingIndex]
                let combinedAliases = existing.aliases + normalized.aliases
                existing = PolishVocabularyEntry(
                    id: existing.id,
                    term: existing.term,
                    aliases: combinedAliases,
                    note: existing.note.isEmpty ? normalized.note : existing.note
                )
                merged[existingIndex] = existing
            } else {
                guard merged.count < max(limit, 0) else { continue }
                indexByKey[key] = merged.count
                merged.append(normalized)
            }
        }
        return merged
    }

    public static func containsCredential(_ entries: [PolishVocabularyEntry]) -> Bool {
        entries.contains { entry in
            entry.term.contains("sk-or-v1-")
                || entry.note.contains("sk-or-v1-")
                || entry.aliases.contains(where: { $0.contains("sk-or-v1-") })
        }
    }
}
