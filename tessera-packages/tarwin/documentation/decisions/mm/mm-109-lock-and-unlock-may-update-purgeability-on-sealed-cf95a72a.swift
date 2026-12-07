import DocKit

/// DocKit conversion of `MM-109` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-109 — Lock and unlock may update purgeability on sealed discardable objects; reclaim…", path: "tarwin/decisions/mm/mm-109-lock-and-unlock-may-update-purgeability-on-sealed-cf95a72a")
enum DecisionMM109LockAndUnlockMayUpdatePurgeabilityCF95A72A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lock and unlock may update purgeability on sealed discardable objects; reclaim continues to reject sealed objects. Lock still reports any loss that occurred before sealing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Purgeability transitions do not write object contents, and sealing already prevents reclaim from discarding the bytes after the transition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 828, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
