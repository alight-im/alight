import DocKit

/// DocKit conversion of `BO-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-043 — Kernel control transfer is a separate proof composition after post-exit handoff publication.", path: "tarwin/decisions/bo/bo-043-kernel-control-transfer-is-a-separate-proof-composition-1d39479e")
enum DecisionBO043KernelControlTransferIsASeparate1D39479E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel control transfer is a separate proof composition after post-exit handoff publication. The aarch64, x64 and rv64 entry points each require the internal measured-handoff token for the same ELF machine, validate a fresh same-architecture secondary-processor hold and the live architecture entry evidence against that token's TBIB address and exact kernel reservation, and only then call the narrow platform transfer boundary with the entry and TBIB physical addresses. x64 additionally walks the active page tables over a read-only physical-memory byte source; aarch64 requires cache-maintenance evidence for exactly the kernel reservation. A boundary that reports failure is terminal, and invalid evidence never calls it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.6 makes the register, translation, interrupt, cache and secondary-CPU hold state part of boot correctness, while control transfer is inherently architecture-specific and nonreturning. Keeping validation and the machine-code boundary separate makes the ordering testable without pretending that a host closure proves a real jump; requiring the handoff token prevents unmeasured or differently placed bytes from reaching the final transfer path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 294, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
