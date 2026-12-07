import DocKit

/// DocKit conversion of `MM-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-026 — One object-level fault driver resolves every backing state and reports the exact…", path: "tarwin/decisions/mm/mm-026-one-object-level-fault-driver-resolves-every-backing-fd3514ec")
enum DecisionMM026OneObjectLevelFaultDriverResolvesFD3514EC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One object-level fault driver resolves every backing state and reports the exact translation the architecture layer may publish: writable only for exclusively owned frames, read-only for shared copy-on-write reads, exception on any restoration failure with no zero-fill fallback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.5 fault resolution must invoke compressed/swap restoration rather than only modeling policy; centralizing the driver keeps the publish-permission discipline (never writable on a shared frame) in one audited place.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 617, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
