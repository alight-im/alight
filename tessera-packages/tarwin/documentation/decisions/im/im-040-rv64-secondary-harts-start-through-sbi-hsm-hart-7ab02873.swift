import DocKit

/// DocKit conversion of `IM-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-040 — rv64 secondary harts start through SBI HSM hart_start at the architecture package's…", path: "tarwin/decisions/im/im-040-rv64-secondary-harts-start-through-sbi-hsm-hart-7ab02873")
enum DecisionIM040Rv64SecondaryHartsStartThroughSbi7AB02873 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 secondary harts start through SBI HSM `hart_start` at the architecture package's `tarwin_rv64_secondary_entry` (§6.7). The boot hart is the one whose identifier the boot chain passes in `a0`; the harts are the device tree's, and the kernel runs on the boot hart alone when the tree names more than the table holds, omits the boot hart, or names a hart firmware does not report stopped through HSM. While harts start, the entry's pages (executable) and each hart's start page (read-only) are mapped at their physical addresses in the kernel root, as the entry's boot-block contract requires, and removed before the stage is published. A hart checks its identifier and `satp` against what the boot hart recorded, takes the upper half of its idle stack's shadow page as its shadow stack and the lower half as its trap lane, installs traps and reports itself online; it then waits with no interrupt source enabled, so the panic path's stop request has nothing to send on rv64 until the IMSIC interrupt files are composed. Under an emulator with no supervisor firmware, `tarwin-image-stage --machine-entry --machine-clint <address>` is the SBI implementation: every hart enters its M-mode code, hart 0 enters the kernel, and each other hart is stopped until `hart_start` raises its machine software interrupt through the CLINT; it answers the base extension's version and probe calls, HSM start, stop and status for the first sixteen harts, and system reset. The processors' trace rings are carved with the memory stage's metadata instead of taken from the page allocator.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.7 names `hart_start` but not which hart is the boot hart, what a partly described machine means, or how the first instructions are mapped; the choices follow IM-039. IPIs on rv64 are IMSIC messages (§5.1 AIA), which need the interrupt files mapped and enabled, a later step; an idle hart that enables no source runs no kernel code a stop would have to interrupt. QEMU's `-bios none` is the only configuration in which machine mode opens Zicfiss and Zicfilp for the supervisor (IM-008), so HSM has to come from the same stand-in. The trace rings grow with the processor count and exceed the page allocator's largest block at eight processors with 4 KiB pages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2283, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
