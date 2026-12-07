import DocKit

/// DocKit conversion of `MM-186` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-186 — The §13.5 fault entry is UserAddressSpace.handlePageFault in tarwin-mm: an architecture…", path: "tarwin/decisions/mm/mm-186-the-13-5-fault-entry-is-useraddressspace-handlepagefault-bde27850")
enum DecisionMM186The135FaultEntryIsBDE27850 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The §13.5 fault entry is `UserAddressSpace.handlePageFault` in `tarwin-mm`: an architecture trap handler decodes its syndrome into an architecture-neutral `PageFault` (address, access, origin, cause) and acts only on the returned outcome — publish one translation, deliver an exception, run the copy routine's fixup, wait for memory, or panic. An unmapped address inside a mapping's guard extent is reported as `guardBelow`/`guardAbove` with the guarded mapping's base, not as a stack overflow. A failure of the backing while a needed frame could not be allocated (no ordinary frame free) is `waitForMemory`, not an exception; any other backing failure is `backingFailure`. A kernel fault outside a user-copy routine, and an instruction fetch attributed to a copy routine, are kernel panics. Large-page proofs are attempted on every resolved fault, smallest transparent kind first, a larger kind only after the smaller proved, and only after four samples (the faulting page's two neighbours and the extent's two ends) are populated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.5 names what the handler resolves and says an unresolvable fault becomes a §11.4 exception, but not the boundary between the three architectures' trap code and memory management. One neutral entry keeps the policy in one place and the arch packages to syndrome decoding. Mappings carry no stack marker, and guards also surround allocator spans (§14), so only the thread layer, which knows the faulting thread's stack mapping, can turn a guard hit into TIR-RT-0021; the mapping base is what it needs to decide. Frame exhaustion is transient under §13.10 reclamation, so killing the faulting thread for it would turn memory pressure into crashes; every other failure (pager, signature, decompression, swap read) is permanent for that page and must never be papered over with zero-filled memory. Kernel memory is wired and kernel code reaches user memory only through the §10.3 copy routines, so any other kernel fault is a kernel bug. The sample check keeps the common sequential-fill and sparse patterns at a constant number of probes per fault: the full proof, whose cost is the extent, runs only on the fault that completes an extent, and `PageFaultProbeCount` exposes that for tests.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1695, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
