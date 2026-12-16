import Foundation
import ZDraftCore

public final class PersonalTermStore {
    public private(set) var terms: [PersonalTerm]
    public private(set) var lastError: String?

    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        let resolvedFileURL = fileURL ?? PersonalTermStore.defaultTermsURL()
        self.fileURL = resolvedFileURL
        do {
            terms = try Self.load(from: resolvedFileURL)
            lastError = nil
        } catch {
            terms = []
            lastError = "Local Polish terms could not be read: \(error.localizedDescription)"
        }
        secureExistingStorage()
    }

    public func relevantHints(
        for sourceText: String,
        limit: Int = 12
    ) -> [PersonalTermHint] {
        let normalizedSource = Self.normalized(sourceText)
        return terms
            .filter { term in
                let minimumEvidence = Self.minimumEvidenceCount(for: term)
                let hasEnoughPositiveEvidence = term.acceptedCount - term.rejectedCount
                    >= minimumEvidence
                guard hasEnoughPositiveEvidence,
                      term.acceptedCount > term.rejectedCount else {
                    return false
                }
                return term.observedForms.contains { observed in
                    let normalizedObserved = Self.normalized(observed)
                    return normalizedSource.contains(normalizedObserved)
                        || Self.containsFuzzyToken(
                            normalizedObserved,
                            in: normalizedSource
                        )
                }
            }
            .sorted { left, right in
                let leftScore = left.acceptedCount - left.rejectedCount
                let rightScore = right.acceptedCount - right.rejectedCount
                if leftScore != rightScore { return leftScore > rightScore }
                return left.lastUsedAt > right.lastUsedAt
            }
            .prefix(limit)
            .map {
                PersonalTermHint(
                    observedForm: $0.observedForms.first ?? $0.canonicalForm,
                    canonicalForm: $0.canonicalForm,
                    evidenceCount: $0.acceptedCount
                )
            }
    }

    public func recordAcceptedTransformation(original: String, polished: String) {
        recordCorrections(before: original, after: polished, source: .acceptedPolish)
    }

    /// Offsets terminology evidence created by an accepted proposal when the
    /// user immediately undoes it. Rejection never creates a new term; it only
    /// suppresses an exact transformation that was previously learned.
    public func recordRejectedTransformation(original: String, polished: String) {
        var didChange = false
        for correction in learnableCorrections(
            before: original,
            after: polished,
            source: .acceptedPolish
        ) {
            guard let index = matchingTermIndex(
                observedForm: correction.observed,
                canonicalForm: correction.canonical
            ) else {
                continue
            }
            terms[index].rejectedCount += 1
            terms[index].lastUsedAt = Date()
            didChange = true
        }
        if didChange {
            save()
        }
    }

    public func recordManualCorrections(before: String, after: String) {
        recordCorrections(
            before: before,
            after: after,
            source: .repeatedManualCorrection
        )
    }

    private func recordCorrections(
        before: String,
        after: String,
        source: PersonalTermSource
    ) {
        for correction in learnableCorrections(
            before: before,
            after: after,
            source: source
        ) {
            recordAcceptance(
                observedForm: correction.observed,
                canonicalForm: correction.canonical,
                source: source
            )
        }
        save()
    }

    private func learnableCorrections(
        before: String,
        after: String,
        source: PersonalTermSource
    ) -> [(observed: String, canonical: String)] {
        TextDiffEngine.diff(original: before, polished: after).hunks.compactMap { hunk in
            let removed = hunk.changedSegments
                .filter { $0.kind == .removed }
                .map(\.text)
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let added = hunk.changedSegments
                .filter { $0.kind == .added }
                .map(\.text)
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.isLearnableTerm(removed),
                  Self.isLearnableTerm(added),
                  (Self.hasCompatibleWritingSystems(removed, added)
                      || Self.isSafeManualCrossScriptAlias(
                          observed: removed,
                          canonical: added,
                          source: source
                      )),
                  Self.normalized(removed) != Self.normalized(added) else {
                return nil
            }
            return (removed, added)
        }
    }

    public func clear() {
        terms = []
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            lastError = nil
            return
        }
        do {
            try FileManager.default.removeItem(at: fileURL)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func recordAcceptance(
        observedForm: String,
        canonicalForm: String,
        source: PersonalTermSource
    ) {
        let index = matchingTermIndex(
            observedForm: observedForm,
            canonicalForm: canonicalForm
        )
        if let index {
            if !terms[index].observedForms.contains(observedForm) {
                terms[index].observedForms.append(observedForm)
            }
            terms[index].acceptedCount += 1
            terms[index].lastUsedAt = Date()
            if Self.sourcePriority(source) > Self.sourcePriority(terms[index].source) {
                terms[index].source = source
            }
        } else {
            terms.append(
                PersonalTerm(
                    observedForms: [observedForm],
                    canonicalForm: canonicalForm,
                    acceptedCount: 1,
                    source: source
                )
            )
        }
    }

    private func matchingTermIndex(
        observedForm: String,
        canonicalForm: String
    ) -> Int? {
        let normalizedObserved = Self.normalized(observedForm)
        let normalizedCanonical = Self.normalized(canonicalForm)
        return terms.firstIndex { term in
            Self.normalized(term.canonicalForm) == normalizedCanonical
                && term.observedForms.contains {
                    Self.normalized($0) == normalizedObserved
                }
        }
    }

    private func save() {
        do {
            let directoryURL = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directoryURL.path
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(terms).write(to: fileURL, options: [.atomic])
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func secureExistingStorage() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: fileURL.deletingLastPathComponent().path
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: fileURL.path
            )
        } catch {
            lastError = error.localizedDescription
        }
    }

    private static func load(from fileURL: URL) throws -> [PersonalTerm] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([PersonalTerm].self, from: data)
    }

    private static func normalized(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func containsFuzzyToken(_ term: String, in source: String) -> Bool {
        guard term.count >= 4 else { return false }
        let compactTerm = compactLatin(term)
        let compactSource = compactLatin(source)
        if compactTerm.count >= 4, compactSource.contains(compactTerm) {
            return true
        }
        return source
            .split { $0.isWhitespace || $0.isPunctuation }
            .map(String.init)
            .contains { similarity(term, normalized($0)) >= 0.8 }
    }

    private static func similarity(_ left: String, _ right: String) -> Double {
        let leftCharacters = Array(left)
        let rightCharacters = Array(right)
        let maximumLength = max(leftCharacters.count, rightCharacters.count)
        guard maximumLength > 0 else { return 1 }
        guard maximumLength <= 64 else { return left == right ? 1 : 0 }

        var previous = Array(0...rightCharacters.count)
        for (leftIndex, leftCharacter) in leftCharacters.enumerated() {
            var current = [leftIndex + 1] + Array(repeating: 0, count: rightCharacters.count)
            for (rightIndex, rightCharacter) in rightCharacters.enumerated() {
                current[rightIndex + 1] = min(
                    previous[rightIndex + 1] + 1,
                    current[rightIndex] + 1,
                    previous[rightIndex] + (leftCharacter == rightCharacter ? 0 : 1)
                )
            }
            previous = current
        }
        return 1 - Double(previous[rightCharacters.count]) / Double(maximumLength)
    }

    private static func isLearnableTerm(_ text: String) -> Bool {
        guard (2...80).contains(text.count),
              !text.contains("\n") else {
            return false
        }
        return text.contains(where: \.isLetter)
    }

    private static func minimumEvidenceCount(for term: PersonalTerm) -> Int {
        switch term.source {
        case .acceptedPolish:
            // A whole-document Accept is weaker evidence than a deliberate
            // manual correction and must not reinforce one model mistake.
            return 2
        case .repeatedManualCorrection:
            return hasCompatibleWritingSystems(
                term.observedForms.first ?? "",
                term.canonicalForm
            ) ? 1 : 2
        case .acceptedCandidate, .importedByUser:
            return 1
        }
    }

    private static func sourcePriority(_ source: PersonalTermSource) -> Int {
        switch source {
        case .acceptedPolish: 0
        case .acceptedCandidate: 1
        case .repeatedManualCorrection: 2
        case .importedByUser: 3
        }
    }

    private static func isSafeManualCrossScriptAlias(
        observed: String,
        canonical: String,
        source: PersonalTermSource
    ) -> Bool {
        guard source == .repeatedManualCorrection,
              observed.count <= 40,
              canonical.count <= 40,
              canonical.unicodeScalars.contains(where: { scalar in
                  switch scalar.value {
                  case 0x0041...0x005A, 0x0061...0x007A: true
                  default: false
                  }
              }),
              canonical.split(whereSeparator: \.isWhitespace).count <= 3 else {
            return false
        }
        return true
    }

    private static func compactLatin(_ text: String) -> String {
        text.lowercased().unicodeScalars
            .filter { scalar in
                switch scalar.value {
                case 0x0030...0x0039, 0x0061...0x007A: true
                default: false
                }
            }
            .map(String.init)
            .joined()
    }

    /// Same-script changes are normally safe spelling candidates. Cross-script
    /// aliases are admitted only from deliberate manual edits and require extra
    /// evidence before they can influence a later request.
    private static func hasCompatibleWritingSystems(
        _ observed: String,
        _ canonical: String
    ) -> Bool {
        !writingSystems(in: observed).isDisjoint(with: writingSystems(in: canonical))
    }

    private static func writingSystems(in text: String) -> Set<WritingSystem> {
        var systems = Set<WritingSystem>()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F:
                systems.insert(.latin)
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
                systems.insert(.cjk)
            default:
                if scalar.properties.isAlphabetic {
                    systems.insert(.other)
                }
            }
        }
        return systems
    }

    private enum WritingSystem {
        case latin
        case cjk
        case other
    }

    private static func defaultTermsURL() -> URL {
        ApplicationEnvironment.current.applicationSupportDirectoryURL
            .appending(path: "personal-terms.json")
    }
}
