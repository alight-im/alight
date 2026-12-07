import DocKit

/// DocKit conversion of `AX-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-052 — The x64 and rv64 kernel builds fail on TARWIN-K0002, as the aarch64 build does…", path: "tarwin/decisions/ax/ax-052-the-x64-and-rv64-kernel-builds-fail-on-ec9d258b")
enum DecisionAX052TheX64AndRv64KernelBuildsEC9D258B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 and rv64 kernel builds fail on `TARWIN-K0002`, as the aarch64 build does (AA-052). `tessera/build/tarwin-kernel/stack-depth-x64.annotations` and `stack-depth-rv64.annotations` state the composition's facts, which turns on the existing step of `build-kernel.sh`: the first thread's entry closure as the callee of `tarwin_<arch>_thread_entry` (followed on x64 by `tarwin_kernel_thread_exit`; the rv64 entry routine calls nothing after the entry and traps on a return), and a limit of 96 activations for the two recursive AVL inserts of `TarwinMM` the kernel links (`KernelAddressLayout.insertNode`, `KernelStackTable.insertNode`), the bound that package documents for them. The entry assemblies' own files gain `jumps tarwin_x64_ap64_common` and `jumps tarwin_rv64_secondary_entry`: each loads the stack pointer with the stack published for the started processor before its one indirect jump, so the target is the root of a new stack, as for `enter_translation`. The x64 tool gains the aliases and stated activation limits of AR-060 but no jump-table proof: the x64 kernel is compiled without jump tables (indirect-branch tracking without NOTRACK), so any indirect jump in compiled x64 code is refused. The budget is 80% of the 24 KiB stack of section 8.3.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 applies to every architecture; until now the x64 and rv64 images were linked without the check and the build only said so. The recursion bound is a fact of the memory package's data structure that no instruction states, so it is an annotation, and the tool refuses the file when a named symbol is missing, so a renamed function stops the build instead of silently losing its bound.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2520, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
