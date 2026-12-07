import DocKit

/// DocKit conversion of `AR-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-065 — The words the rv64 entry assembly reads through tp (and through sscratch on entry from…", path: "tarwin/decisions/ar/ar-065-the-words-the-rv64-entry-assembly-reads-through-4e4c59a6")
enum DecisionAR065TheWordsTheRv64EntryAssembly4E4C59A6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The words the rv64 entry assembly reads through `tp` (and through `sscratch` on entry from user mode) are one kcore per-CPU variable, `RvPerCPUControl`, declared first in an `RvPerCPUSection` and therefore at offset 0 of every hart's block (`PerCPUBlock.swift`); its stored properties are in the order of the `TARWIN_RV64_PERCPU_*` offsets, and `PerCPUBlockTests` compares the Swift layout with the assembly source and with `Rv64PerCPULayout`. Other kernel packages declare their per-CPU variables in the same section with `declare(_:)`, and reach the current hart's instance with `rvPerCPUVariable(_:in:)` (`rv64PerCPUBase()`, which is `tp`) or another hart's with `slot(_:forCPU:firstBlock:)`. `initializeBlock(base:control:sv57:)` refuses a base the section does not admit, an exception stack top that is zero, misaligned or not a canonical kernel address, a shadow stack pointer that is not a multiple of eight or not a canonical kernel address, and a thread stack top that is neither zero nor an aligned kernel address, writes the control variable and zeroes the rest of the block. Blocks are 16-byte aligned (`Rv64PerCPULayout.alignment`, KC-027). `initializeRv64PerCPUControlBlock` stays for callers that keep only the control words; a test holds the two to the same words. `tests/IPIProbe/run.sh` runs two QEMU harts on blocks built this way, with two probe-declared variables behind the control words that each hart's interrupt handler updates through its own `tp` and the boot hart reads through the other's block afterwards.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        As AA-060 and AX-057. The scratch words the entry uses before it has a register free (`entryT6`, `entrySP` and the rest) are fields of the variable too, so nothing a package declares can land on them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2644, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
