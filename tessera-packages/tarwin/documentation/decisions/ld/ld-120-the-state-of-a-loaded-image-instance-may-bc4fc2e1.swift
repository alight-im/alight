import DocKit

/// DocKit conversion of `LD-120` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-120 — The state of a loaded image instance may be held in a protected code-signing record…", path: "tarwin/decisions/ld/ld-120-the-state-of-a-loaded-image-instance-may-bc4fc2e1")
enum DecisionLD120TheStateOfALoadedImageBC4FC2E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The state of a loaded image instance may be held in a protected code-signing record (SE-049) whose identifier is the image's build identifier. `NativeExecutableSegment.prepareProtected` publishes a page only when the record says exactly this instance (identifier and generation) is executable, verifies the frame, and on failure stores `invalid` through the gated writer. A failed page is refused and its process terminated even when that store cannot be made; the result then carries the gate's outcome (`invalidatedUnrecorded`) instead of reporting a recorded invalidation. A record that is loading, invalid, emptied or naming another image refuses the page without a store. `NativeCodeFaultState` remains for callers that keep the flag in ordinary kernel memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3 rule 2 makes verification failure permanent for the image, and section 25.2 lists code-signing state as protected data; an in-memory flag can be cleared by a kernel write primitive, a protected record cannot be made executable again by any gated write. The spec does not say what page-in does when the gate itself fails; refusing the page is the only fail-closed answer, and hiding the unrecorded state would let later page-ins of the same image succeed unnoticed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1640, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
