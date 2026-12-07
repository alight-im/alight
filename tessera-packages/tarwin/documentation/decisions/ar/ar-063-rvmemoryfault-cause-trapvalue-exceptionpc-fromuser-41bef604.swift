import DocKit

/// DocKit conversion of `AR-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-063 — rvMemoryFault(cause:trapValue:exceptionPC:fromUser:copyFaults:leaf:shadowStackInstructio…", path: "tarwin/decisions/ar/ar-063-rvmemoryfault-cause-trapvalue-exceptionpc-fromuser-41bef604")
enum DecisionAR063RvmemoryfaultCauseTrapvalueExceptionpcFromuser41BEF604 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `rvMemoryFault(cause:trapValue:exceptionPC:fromUser:copyFaults:leaf:shadowStackInstruction:)` is the rv64 half of the page-fault entry (AA-053, AX-054). It answers the instruction, load and store page faults and one store access fault, and returns nil for interrupts, misaligned and every other access fault and all other causes. scause names the access and not the reason, so the caller passes the leaf entry its walk of the faulting address space finds for stval (nil where the walk ends at an entry that is not valid): the cause is `translation` when there is no valid leaf or the leaf's accessed bit (for a store, accessed and dirty) is clear, else `permission`. Zicfiss reports both of its rule violations as store access faults; the decoder accepts a store access fault only when the leaf is valid and exactly one of "the leaf is a shadow-stack page" and "the instruction is a shadow-stack access" holds, as a `permission` write with `shadowStack` set. `rvIsShadowStackAccess(instruction:)` recognizes `sspush` and `sspopchk` of ra and t0 in both lengths and `ssamoswap.w/.d`; the caller reads the instruction at sepc. Every shadow-stack access is a write, as the hart reports it. A kernel fault at a user-copy access instruction is `kernelUserCopy` with the fixup, including the store access fault of a copy to shadow-stack memory, which `rvExceptionDisposition` (no leaf) classifies as a kernel panic; the composition asks `rvMemoryFault` first. stval is taken as reported: the port never sets senvcfg.PMM.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec is silent on how rv64 separates a missing translation from a refused one. TarwinMM decides from its own lookup and uses the cause only for tag checks, so a leaf read after the trap (which another hart may have repaired meanwhile) is enough and costs one walk the composition's fault path makes anyway. Leaving store access faults to the disposition would turn a system call given a shadow-stack address as its output buffer into a kernel panic, and a shadow-stack pivot by a user thread into a bus error instead of section 11.4's shadow-stack exception. A store access fault that the two rules do not explain stays a physical memory protection or bus failure (section 18.5).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2525, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
