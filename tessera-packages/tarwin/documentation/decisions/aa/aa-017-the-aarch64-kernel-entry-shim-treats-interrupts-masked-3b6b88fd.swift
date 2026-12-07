import DocKit

/// DocKit conversion of `AA-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-017 — The aarch64 kernel entry shim treats “interrupts masked” in §6.6 as every DAIF…", path: "tarwin/decisions/aa/aa-017-the-aarch64-kernel-entry-shim-treats-interrupts-masked-3b6b88fd")
enum DecisionAA017TheAarch64KernelEntryShimTreats3B6B88FD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 kernel entry shim treats “interrupts masked” in §6.6 as every DAIF architected exception mask bit being set, and rejects the handoff unless x0 is a nonzero 4 KiB-aligned TBIB address, SCTLR_EL2 has the MMU off and little-endian state, and the CPU is at EL2. Cache cleaning, TBIB contents and exclusion of secondary CPUs remain boot-composition proofs because the shim cannot observe them locally.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 defines entry state but not how much of it the kernel validates. Failing closed on the locally observable contract prevents a malformed boot-chain handoff from executing kernel composition with an unaligned block, an active translation regime or a missing exception mask; the narrower parts that need memory-map or firmware evidence remain with the composition that can prove them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1477, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
