import DocKit

/// DocKit conversion of `MM-201` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-201 — The tagged kernel heap is bound to aarch64's memory tagging in a package of its own…", path: "tarwin/decisions/mm/mm-201-the-tagged-kernel-heap-is-bound-to-aarch64-13b40c94")
enum DecisionMM201TheTaggedKernelHeapIsBound13B40C94 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The tagged kernel heap is bound to aarch64's memory tagging in a package of its own, `tarwin-mm/ports` (`TarwinMMPorts`), because TarwinMM depends on kcore alone (§36.1) and the binding joins it to `tarwin-arch-aarch64`. `armHeapTagPlatform()` is the `MemoryTagPlatform` of MM-200: a tag is drawn with IRG and stored with STG on each 16-byte granule through the heap's untagged address. `armStartKernelHeapTagging(machineWideFeatures:seed:)` is what each processor runs before it uses the heap: it seeds the processor's tag generator from 16 bits of kernel entropy, excludes tag 15 from generation (the tag kernel-half untagged addresses carry, which TCMA1 leaves unchecked, AR-036), sets synchronous kernel tag checking and clears PSTATE.TCO; it returns false and leaves checking off without machine-wide memory tagging or with a zero seed. The generator is the architecture's seeded sequence (GCR_EL1.RRND clear), so tags are unpredictable from the kernel's entropy on every implementation rather than from an implementation-defined source. `kernelHeapTagPolicy(memoryTaggingOnEveryProcessor:)` chooses `.synchronousMTE` or the quarantine; x64 and rv64 have no memory tagging and always take the quarantine. The heap's own zero fill and tag stores go through untagged addresses and are therefore unchecked; this requires the heap's memory to be mapped in the kernel half with the tagged memory attribute, which `ArmKernelTranslation.insertDirectMap(tagged: true)` gives. `ports/check-embedded.sh` compiles the package as kernel code for the three targets; `ports/tests/TaggedHeapProbe/run.sh` runs `HeapArena` and `LargeObjectAllocator` at EL2 on QEMU's virt machine with tag storage, where the processor's tag check decides each access.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.3 says the heap "is tagged with random tags, retagged on free, and checked synchronously" and names no instructions, generator mode or reserved tag.
        """#)

        DocText("Additional implementation rationale").docHeading(1).tocID("additional-implementation-rationale")

        DocMarkdown(#"""
        Allowed by §14.3 and TW-005; without it the heap of MM-200 had no processor behind its two callbacks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1710, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
