import Foundation

/// Shared by the native editor and Accessibility host. The host must separately verify
/// field identity, focus, composition state and service access before retaining a request.
public enum CompletionSchedulingPolicy {
    public static func debounceMilliseconds(for input: TextInputSnapshot) -> Int {
        guard validCaret(in: input), let last = input.prefix.last else { return 250 }
        return last.isWhitespace || last.isPunctuation ? 150 : 250
    }

    public static func canRetainRequest(origin: TextInputSnapshot, current: TextInputSnapshot) -> Bool {
        guard origin.bundleIdentifier == current.bundleIdentifier,
              validCaret(in: origin), validCaret(in: current) else { return false }
        if origin == current { return true }
        let addedLength = current.text.utf16.count - origin.text.utf16.count
        guard (1...64).contains(addedLength),
              current.selection.location == origin.selection.location + addedLength else { return false }
        let inserted = (current.text as NSString).substring(with: NSRange(
            location: origin.selection.location, length: addedLength
        ))
        guard !inserted.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }) else { return false }
        // Compare the complete surrounding text: edits elsewhere, deletion, selection and
        // caret navigation must not inherit an answer generated for an earlier input.
        return current.prefix.hasPrefix(origin.prefix) && current.suffix == origin.suffix
    }

    public static func rebasedCandidate(
        _ candidate: String, origin: TextInputSnapshot, current: TextInputSnapshot
    ) -> String? {
        guard canRetainRequest(origin: origin, current: current) else { return nil }
        if origin == current { return candidate }
        return CompletionPolicy.typeThroughRemainder(previous: origin, current: current, suggestion: candidate)
    }

    private static func validCaret(in input: TextInputSnapshot) -> Bool {
        input.selection.length == 0
            && CompletionPolicy.isCharacterBoundary(input.selection.location, in: input.text as NSString)
    }
}
