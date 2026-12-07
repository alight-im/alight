import DocKit

/// DocKit conversion of `AX-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-057 — The words the x64 entry assembly reads through the GS base are one kcore per-CPU…", path: "tarwin/decisions/ax/ax-057-the-words-the-x64-entry-assembly-reads-through-5806ae72")
enum DecisionAX057TheWordsTheX64EntryAssembly5806AE72 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The words the x64 entry assembly reads through the GS base are one kcore per-CPU variable, `X64PerCPUControl`, declared first in an `X64PerCPUSection` and therefore at offset 0 of every CPU's block (`PerCPUBlock.swift`); its stored properties are in the order of the `TARWIN_X64_PERCPU_*` offsets, and `PerCPUBlockTests` compares the Swift layout with the assembly source and with `X64PerCPULayout`. Other kernel packages declare their per-CPU variables in the same section with `declare(_:)`, and reach the current CPU's instance with `x64PerCPUVariable(_:in:)` (the GS base) or another CPU's with `slot(_:forCPU:firstBlock:)`. `initializeBlock(base:control:la57:)` refuses a base the section does not admit, a stack top that is zero, not 16-byte aligned or not a canonical kernel address, and a thread stack top that is neither zero nor such an address, writes the control variable and zeroes the rest of the block. Blocks are 64-byte aligned (`X64PerCPULayout.alignment`, stated to the section with KC-027's `requireBlockAlignment`). `x64InstallPerCPUBase(_:section:)` installs a block of the section's size. `initializeX64PerCPUControlBlock` and `x64InstallPerCPUBase(_:bytes:)` stay for callers that keep only the control words; a test holds the two to the same words. `tests/IPIProbe/run.sh` runs two QEMU CPUs on blocks built this way, with two probe-declared variables behind the control words that each CPU's interrupt handler updates through its own GS base and the boot CPU reads through the other's block afterwards.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The same reasons as aarch64 (AA-060): section 8.4 requires per-CPU variables to be declared through kcore's per-CPU storage type, and the control words were raw offsets beside it, so a package adding a variable had no way to share the block with them. The entry assembly fixes offsets from the base, so the control variable has to be first. A stack top the processor would fault on loading is refused when the block is built, not at the first interrupt.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2643, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
