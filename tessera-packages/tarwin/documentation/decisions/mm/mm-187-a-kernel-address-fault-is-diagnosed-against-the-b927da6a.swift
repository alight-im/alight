import DocKit

/// DocKit conversion of `MM-187` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-187 — A kernel-address fault is diagnosed against the kernel stack table by…", path: "tarwin/decisions/mm/mm-187-a-kernel-address-fault-is-diagnosed-against-the-b927da6a")
enum DecisionMM187AKernelAddressFaultIsDiagnosedB927DA6A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A kernel-address fault is diagnosed against the kernel stack table by `KernelStackTable.diagnoseFault(at:)`, which reports the owning thread or per-CPU stack and one of: overflow (the guard page), shadow stack, retired stack, or data stack. A stack that is retiring reports `retiredStack` for every address in it until its shootdown completes. The diagnosis never makes the fault recoverable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.3 gives every kernel stack a guard page below it but does not say how a hit is told from any other bad kernel access. Kernel memory is wired, so the fault is fatal either way; what differs is the diagnostic, and a stack overflow reported as a wild pointer sends whoever reads the panic to the wrong place. Extents in the table never overlap, so the extent with the greatest base not above the address is the only candidate and one tree descent answers it at the 4,096-CPU, many-thousand-thread scale. A retiring stack's translations are being removed, so a fault anywhere in it is a use after the owner's exit, not an overflow, and is named as such.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1696, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
