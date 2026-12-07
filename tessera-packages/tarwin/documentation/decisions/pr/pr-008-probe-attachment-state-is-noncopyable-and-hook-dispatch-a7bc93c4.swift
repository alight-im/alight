import DocKit

/// DocKit conversion of `PR-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-008 — Probe attachment state is noncopyable, and hook dispatch borrows it.", path: "tarwin/decisions/pr/pr-008-probe-attachment-state-is-noncopyable-and-hook-dispatch-a7bc93c4")
enum DecisionPR008ProbeAttachmentStateIsNoncopyableAndA7BC93C4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Probe attachment state is noncopyable, and hook dispatch borrows it. Detach is the single ownership transition that unpublishes, drains and then releases the image and every map pin exactly once.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 does not define the representation of attachment state. A copyable state object could detach twice or keep a stale copy alive after drainage, double-releasing image and map pins or letting a hook observe detached state; move-only state makes the kernel composition prove single ownership at compile time.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 339, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
