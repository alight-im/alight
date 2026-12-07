import DocKit

/// DocKit conversion of `TS-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-066 — EEVDF virtual-service and class-clock arithmetic carries fractional numerators across scheduler events.", path: "tarwin/decisions/ts/ts-066-eevdf-virtual-service-and-class-clock-arithmetic-carries-c2818d36")
enum DecisionTS066EevdfVirtualServiceAndClassClockC2818D36 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        EEVDF virtual-service and class-clock arithmetic carries fractional numerators across scheduler events. A thread's numerator uses its fixed weight and migrates with its slot; a class clock carries one numerator for the last nonzero aggregate weight, converting that remainder by floor when the weight changes. Timer prediction includes the current remainder rather than treating the integer clock as the whole rational position.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 requires EEVDF but does not fix integer rounding. Independently flooring every accounting interval makes eligibility depend on irrelevant timer probes and preemption boundaries, so two executions with the same service can diverge. Per-thread weights are immutable, making exact numerator carry possible there. Aggregate class weights change with the runnable set; a floor conversion is the monotone fixed-storage approximation at those discrete changes, while all intervals with unchanged weight accumulate exactly rather than losing fractional virtual time.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1427, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
