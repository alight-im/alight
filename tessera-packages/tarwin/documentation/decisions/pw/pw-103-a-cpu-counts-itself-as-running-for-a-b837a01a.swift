import DocKit

/// DocKit conversion of `PW-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-103 — A CPU counts itself as running for a process before it checks that the account is still…", path: "tarwin/decisions/pw/pw-103-a-cpu-counts-itself-as-running-for-a-b837a01a")
enum DecisionPW103ACpuCountsItselfAsRunningB837A01A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A CPU counts itself as running for a process before it checks that the account is still the one its token names, and the ledger closes the account to new runs before it reads that count; both steps are sequentially consistent. A close while a CPU runs for the account is refused and leaves it open; a token of a closed account, or of a reused slot, charges nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Without the order, a CPU could start charging a slot between the ledger's check and the slot's reuse, and the next process would be billed for it. With it, one of the two always sees the other.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1887, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
