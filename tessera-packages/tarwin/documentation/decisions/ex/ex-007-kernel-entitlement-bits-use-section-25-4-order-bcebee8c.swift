import DocKit

/// DocKit conversion of `EX-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-007 — Kernel entitlement bits use section 25.4 order in bits 0...7; Ember driver query indexes occupy bits 32...63.", path: "tarwin/decisions/ex/ex-007-kernel-entitlement-bits-use-section-25-4-order-bcebee8c")
enum DecisionEX007KernelEntitlementBitsUseSection25BCEBEE8C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel entitlement bits use section 25.4 order in bits 0...7; Ember driver query indexes occupy bits 32...63. The effective set is the executable image set intersected with the job ceiling.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 9.5 requires signed-job limiting and intersection but does not publish a kernel-internal bitset encoding. The upper half keeps driver-defined Ember queries separate from kernel gates while remaining inside JobLimits' 64-bit mask.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 587, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
