import DocKit

/// DocKit conversion of `EX-147` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-147 — KernelTaskContext runs Process.create when its machine is a ProcessLaunchMachine, a…", path: "tarwin/decisions/ex/ex-147-kerneltaskcontext-runs-process-create-when-its-machine-is-a5b23158")
enum DecisionEX147KerneltaskcontextRunsProcessCreateWhenItsA5B23158 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelTaskContext` runs `Process.create` when its machine is a `ProcessLaunchMachine`, a refinement of `CallMachine` whose `prepareProcess` builds the address space, loads the image and sets keys, tagging mode, `vscale`, shadow-stack configuration and system-call range, and returns the map, the main thread's launch record, the executable's declared entitlements, the handle salt and the process's storage. The kernel then makes the process, admits the main thread, installs the bootstrap channel as the child's one handle, and commits in one step under the caller's table lock: the process handle is installed and the caller's bootstrap handle taken (`HandleTable.takeForKernel`, which refuses a name closed or reused since it was resolved). Any failure before or at the commit ends the child (`terminate`), which releases its map and storage and closes what it held; the caller's table is unchanged. The identity is recorded in `ProcessCallState.identity` and the main thread in `mainThread`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The parts of rule 1 that belong to memory management, the loader and the architecture stay behind one protocol, as thread stacks do (`prepareThread`); a refinement keeps every existing `CallMachine` conformer compiling. Committing last means no failure path has to give a handle back to a table another thread of the caller may have filled. Installing the channel in the child before removing it from the caller keeps the object alive across the commit without a lock held over two process tables (same lock class, never nested).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 937, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
