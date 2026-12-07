import DocKit

/// DocKit conversion of `OB-131` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-131 — A debugger memory mutation already proved impossible by the composition's memory-map…", path: "tarwin/decisions/ob/ob-131-a-debugger-memory-mutation-already-proved-impossible-by-4f9efda2")
enum DecisionOB131ADebuggerMemoryMutationAlreadyProved4F9EFDA2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A debugger memory mutation already proved impossible by the composition's memory-map evidence is refused before one machine byte changes. With a valid OB-125 region list, `M` and `X` writes whose range is not wholly covered by `ram` receive the error reply without any write access, and `Z0` software-breakpoint insertion is refused the same way where the architecture's break instruction for the asked kind and address would not lie wholly in `ram`. Clearing a breakpoint is never gated, because bytes already planted must always go back; reads keep per-byte prevalidation because they cannot mutate. Without a valid memory map the accessors remain the machine's own answer. Coverage follows the region list exactly: a hole, `rom` or `flash` memory, a range straddling a region end or wrapping the address space is forbidden, while contiguous `ram` coverage is accepted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-125's memory map exists so the debugger does not probe holes or plant break instructions where the machine cannot patch them. Gating only individual reads or validating after a partial write would make the map advisory rather than mutation authority, while gating breakpoint removal could strand a mutation already made. Refusing before the first write preserves atomic failure behavior without inventing memory evidence where no valid map exists. Tests: memory-map write, breakpoint insertion/clearing, hole, ROM/flash, straddle, wrap and no-map cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 17, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
