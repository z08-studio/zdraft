import AppKit
@testable import ZDraft

@MainActor
func draftDocument(containing view: NSView?) -> DraftDocumentView? {
    var ancestor = view
    while let current = ancestor {
        if let document = current as? DraftDocumentView { return document }
        ancestor = current.superview
    }
    return nil
}
