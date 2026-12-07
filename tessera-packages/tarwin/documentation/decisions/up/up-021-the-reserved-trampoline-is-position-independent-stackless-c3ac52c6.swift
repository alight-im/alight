import DocKit

/// DocKit conversion of `UP-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-021 — The reserved trampoline is position-independent, stackless code (trampoline/<isa>.S…", path: "tarwin/decisions/up/up-021-the-reserved-trampoline-is-position-independent-stackless-c3ac52c6")
enum DecisionUP021TheReservedTrampolineIsPositionIndependentC3AC52C6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The reserved trampoline is position-independent, stackless code (`trampoline/<isa>.S`, between `tarwin_soft_reboot_trampoline` and `tarwin_soft_reboot_trampoline_end`) that the running kernel copies to the trampoline page (`tarwin_soft_reboot_install`) and calls at its physical address under a translation that maps that page at its own address. It establishes the §6.6 entry state and jumps: aarch64 masks DAIF, cleans the block, map, boot set and kernel to the point of coherency, clears SCTLR_EL2 M and C, invalidates the instruction cache and EL2 translations, and enters with x0 = block; x64 disables interrupts, clears CR4.PCIDE and PGE, loads an identity root built in reserved memory (`writeX64IdentityRoot`: every address below a limit, 1 GiB leaves where the processor has them, else 2 MiB) and enters with rdi = block; rv64 clears sstatus.SIE and sie, writes satp = 0, fences, and enters with a0 = hart id and a1 = block. Registers that are not arguments are zeroed. `SoftRebootJump` computes the arguments and refuses an entry outside the placed kernel.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.3 step 3 names a reserved trampoline but not its contract, and §6.6 fixes the state a kernel may assume. The code that turns translation off must run from a page mapped at its own address, and it must not live in the old image, which the next kernel may reuse. Kept in this package because the `tarwin-arch-*` packages are another owner's; it uses no symbol of theirs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2107, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
