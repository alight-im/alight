import DocKit

/// DocKit conversion of `AA-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-060 — The words the aarch64 entry assembly reads through the per-CPU base are one kcore…", path: "tarwin/decisions/aa/aa-060-the-words-the-aarch64-entry-assembly-reads-through-5be9f9dd")
enum DecisionAA060TheWordsTheAarch64EntryAssembly5BE9F9DD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The words the aarch64 entry assembly reads through the per-CPU base are one kcore per-CPU variable, `ArmPerCPUControl`, declared first in an `ArmPerCPUSection` and therefore at offset 0 of every CPU's block; its stored properties are in the order of the `TARWIN_PERCPU_*` offsets, and `PerCPUBlockTests` compares the Swift layout with the assembly header. Other kernel packages declare their per-CPU variables in the same section with `declare(_:)`, and reach the current CPU's instance with `armPerCPUVariable(_:in:)` (TPIDR_EL2 under VHE, the register the kernel's TPIDR_EL1 accesses reach) or another CPU's with `slot(_:forCPU:firstBlock:)`. `initializeBlock(base:control:)` refuses a base the section does not admit, an exception stack top that is zero or not 16-byte aligned and a misaligned thread stack top, writes the control variable and zeroes the rest of the block. Blocks are 16-byte aligned (KC-027). `armRequestThreadWork`, `armTakeThreadWork` and `armPublishThreadStackTop` access the variable's fields instead of raw offsets. `tests/IPIProbe/run.sh` runs two QEMU CPUs on blocks built this way, with two probe-declared variables behind the control words that each CPU's interrupt handler updates through its own base.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.4 requires per-CPU variables to be declared through kcore's per-CPU storage type; the control words were raw offsets beside it, so a package adding a variable had no way to share the block with them. The entry assembly fixes offsets from the base, so the control variable has to be first, and the section cannot be built if that ever stops holding. Zeroing the tail gives every declared variable a defined first value on every CPU.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2626, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
