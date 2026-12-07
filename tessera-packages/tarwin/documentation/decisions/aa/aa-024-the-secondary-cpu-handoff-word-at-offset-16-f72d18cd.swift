import DocKit

/// DocKit conversion of `AA-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-024 — The secondary CPU handoff word at offset 16 is the nonzero 8-byte-aligned physical…", path: "tarwin/decisions/aa/aa-024-the-secondary-cpu-handoff-word-at-offset-16-f72d18cd")
enum DecisionAA024TheSecondaryCpuHandoffWordAtF72D18CD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The secondary CPU handoff word at offset 16 is the nonzero 8-byte-aligned physical address of the machine-wide 80-byte kernel PAC key block, superseding the reserved-zero word of AA-018; offset 24 remains reserved zero. The shim validates the scalar shape and rejects all-zero key material before installing anything.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        AA-018 explicitly reserved offset 16 as the versioned extension boundary for exactly this kind of state. Keys must reach the secondary before its first kernel code per section 6.7, and the physical handoff is the only channel available while the MMU is off; validating nonzero material catches composition copy failures at the earliest point.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1484, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
