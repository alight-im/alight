import DocKit

/// DocKit conversion of `KC-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-008 — kcore epochs use monotonically advancing 55-bit epochs in caller-owned per-CPU seq-cst…", path: "tarwin/decisions/kc/kc-008-kcore-epochs-use-monotonically-advancing-55-bit-epochs-535331f6")
enum DecisionKC008KcoreEpochsUseMonotonicallyAdvancing55535331F6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore epochs use monotonically advancing 55-bit epochs in caller-owned per-CPU seq-cst slots, with bit 63 as the active bit, bits 62...55 as a bounded nesting depth, and no implicit retirement queue. Enrollment publishes the slot and rereads the global epoch in the seq-cst total order before any protected access; reclamation scans exactly the online CPU slots and requires every active reader to be in a newer epoch. Exhaustion fails closed instead of recycling an epoch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1 requires epoch deferred reclamation but leaves the enrollment and scan protocol unspecified. Seq-cst publication/reload closes the scanner race without sleeping or assuming a scheduler lock, preserving the outermost epoch across nested interrupting readers is the conservative exact rule, explicit caller storage preserves §8.2's no-implicit-allocation rule, and scanning online CPUs is bounded by the hardware composition rather than by the number of retired objects. A finite monotonic space cannot safely wrap without a much larger machine-wide quiescent proof, so exhaustion is fatal composition state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1471, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
