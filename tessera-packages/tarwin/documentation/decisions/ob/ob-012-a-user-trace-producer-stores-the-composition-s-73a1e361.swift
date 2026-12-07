import DocKit

/// DocKit conversion of `OB-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-012 — A user trace producer stores the composition's opaque 64-bit thread identity and…", path: "tarwin/decisions/ob/ob-012-a-user-trace-producer-stores-the-composition-s-73a1e361")
enum DecisionOB012AUserTraceProducerStoresThe73A1E361 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A user trace producer stores the composition's opaque 64-bit thread identity and compares it only after the shared-page enabled bit. Wrong-thread enabled writes are rejected before timestamp, content or ring work; disabled writes remain the mandated single enabled-bit compare.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.2 requires per-thread rings but does not expose a portable thread identifier to the ring format. Making the identity opaque keeps the record unchanged and lets LibTessera use its native thread token, while checking after enablement preserves the zero-work disabled fast path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 402, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
