import DocKit

/// DocKit conversion of `MM-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-007 — Host-side MTE heap tests model architecturally tagged pointers in pointer bits 56...59…", path: "tarwin/decisions/mm/mm-007-host-side-mte-heap-tests-model-architecturally-tagged-d6396d2c")
enum DecisionMM007HostSideMteHeapTestsModelD6396D2C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Host-side MTE heap tests model architecturally tagged pointers in pointer bits 56...59, with untagging sign-extending bit 55 so kernel-high-half addresses round-trip, and inject the platform random-tag draw. Tagged allocations are retagged on free and may reuse the slot immediately; non-MTE heaps keep the batch quarantine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.3 differentiates MTE tag protection from non-MTE quarantine, but the host cannot execute architected tag instructions. A logical model still validates allocator state transitions without inventing a second kernel format; sign extension is the existing architecture meaning of removing a top-byte tag, not a second representation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 598, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
