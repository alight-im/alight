import DocKit

/// DocKit conversion of `KC-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-012 — Interrupt-masking spin locks in kcore are generic over a caller-supplied…", path: "tarwin/decisions/kc/kc-012-interrupt-masking-spin-locks-in-kcore-are-generic-046a4024")
enum DecisionKC012InterruptMaskingSpinLocksInKcore046A4024 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Interrupt-masking spin locks in kcore are generic over a caller-supplied `KernelInterruptMask` object rather than reading any ISA register directly. Masking happens before the first acquisition atomic and restoration after the lock's release edge; a failed try masks and immediately restores, transferring no token. Both test-and-set and FIFO ticket forms return the architecture's complete prior mask token to the caller, which must present exactly that token at unlock on the same CPU.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1 requires spin-lock variants that mask interrupts, while section 8.2 makes kcore architecture-independent. Hiding DAIF, EFLAGS or sie access inside kcore would violate the layer boundary, and a boolean token cannot represent nested masks exactly. Putting the ordering in the generic lock removes the recurring race in which a lock is acquired before interrupts are masked or interrupt state is restored before the release edge; keeping token ownership explicit avoids inventing per-CPU nesting state or allocating a token object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1495, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
