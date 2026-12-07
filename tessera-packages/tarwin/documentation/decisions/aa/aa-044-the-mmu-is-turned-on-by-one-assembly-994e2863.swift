import DocKit

/// DocKit conversion of `AA-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-044 — The MMU is turned on by one assembly routine, tarwin_aarch64_enable_translation (armEnableTranslation).", path: "tarwin/decisions/aa/aa-044-the-mmu-is-turned-on-by-one-assembly-994e2863")
enum DecisionAA044TheMmuIsTurnedOnBy994E2863 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The MMU is turned on by one assembly routine, `tarwin_aarch64_enable_translation` (`armEnableTranslation`). The caller, running at physical addresses as section 6.6 leaves it, builds the kernel root and an `ArmTransitionTranslation`: a lower-half root that maps only the pages holding that routine, at their physical addresses, privileged read-execute. The routine checks that translation is off, E2H is set, interrupts are masked, both roots are aligned and distinct, and the continuation and its stack are in the upper half; it then writes TCR, MAIR and both roots, invalidates the local TLB, writes SCTLR_EL2 and branches to the continuation on the new stack. A refusal changes no register. `armRetireTransitionRoot` then installs another lower-half root and invalidates all of stage one, and refuses unless its own code, return address, stack and vectors are in the upper half.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 enters the kernel with the MMU off and section 13.1 puts the kernel in the upper half, but neither says how execution moves between them. The instruction after the SCTLR write is fetched through the new tables, so its page needs a translation equal to its physical address; mapping only that page, never writable and never visible to EL0, keeps the identity window as small as it can be, and retiring it with a full invalidation leaves no cached translation of it. Checking the upper-half addresses before the first write turns a wrong argument into a refusal instead of a fetch from unmapped memory with no usable vectors.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1511, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
