import DocKit

/// DocKit conversion of `AR-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-022 — An rv64 machine context has a machine-dependent size of 448 fixed bytes plus 32 × vlenb…", path: "tarwin/decisions/ar/ar-022-an-rv64-machine-context-has-a-machine-dependent-eadf898d")
enum DecisionAR022AnRv64MachineContextHasAEADF898D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An rv64 machine context has a machine-dependent size of 448 fixed bytes plus `32 × vlenb` bytes for v0...v31, with vector type/length/start/csr in the fixed header. Every hart admitted to one Tarwin SMP machine must report the same nonzero power-of-two `vlenb`; the discovery snapshot carries it in word 6 and context switch compares it on both contexts before restoring vector state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 makes RVV ordinary vector state eager, while the vector architecture leaves VLEN implementation-specific. A fixed small context would either truncate vector state or impose an unsupported architecture limit; dynamic pinned storage preserves every register at any VLEN. Heterogeneous VLEN cannot preserve TVISA's process-wide `vscale` across migration, so uniformity is platform admission evidence rather than a scheduler special case.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1352, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
