import DocKit

/// DocKit conversion of `AA-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-052 — The aarch64 kernel build fails on TARWIN-K0002.…", path: "tarwin/decisions/aa/aa-052-the-aarch64-kernel-build-fails-on-tarwin-k0002-d1c3d887")
enum DecisionAA052TheAarch64KernelBuildFailsOnD1C3D887 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 kernel build fails on `TARWIN-K0002`. `tessera/build/tarwin-kernel/build-kernel.sh` runs `tarwin-stack-depth-aarch64` on the link it has just made, before it converts the link to the image, with the entry assembly's annotation file followed by the composition's `stack-depth-aarch64.annotations`. The budget is 80% of the 32 KiB thread stack of section 8.3 for every root, although the boot stacks the link reserves are 64 KiB each. The composition states one fact: `tarwin_aarch64_thread_entry` calls the first thread's entry, named by the symbol of the C-convention closure `ImageBoundaries.swift` keeps in `virtualStage`, and `tarwin_kernel_thread_exit`. A partial image (`TARWIN_KERNEL_PARTIAL=1`) is checked as linked. The step runs only for an architecture whose composition file exists; for x64 and rv64 the build prints that the stack depth was not checked.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 says the build computes the depth and fails; until now only probe images were held to it (AA-045). The spec does not say which stack size a boot stack is measured against: the smaller, specified size is used so that code proven on the boot stacks is also proven on any thread stack the scheduler later gives it. The first thread's entry cannot be read from the image (the entry routine calls a register loaded from a context record), and a closure has only a mangled name; the tool refuses an annotation naming a symbol the image lacks, so a rename or a changed closure stops the build instead of leaving the first thread unmeasured. x64 and rv64 are left unchecked rather than annotated function by function because their tools do not prove compiler jump tables from the image (AA-051 is aarch64 only): on the linked x64 kernel `tarwin-stack-depth-x64` reports indirect jumps in compiled Swift of three packages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2377, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
