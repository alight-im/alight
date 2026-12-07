import DocKit

/// DocKit conversion of `TS-179` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-179 — ThreadCpu and ProcessCpu accounting transitions have mutation-and-replan forms.", path: "tarwin/decisions/ts/ts-179-threadcpu-and-processcpu-accounting-transitions-have-a5c88104")
enum DecisionTS179ThreadcpuAndProcesscpuAccountingTransitionsHaveA5C88104 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ThreadCpu and ProcessCpu accounting transitions have mutation-and-replan forms. Each form validates a live Monotonic center registration before touching the lane, converts the queue checkpoint and accounting sample into that center publication, and reprograms the owning CPU's one-shot comparator before returning; empty and stopped-clock publications are deliberate mutations that can disarm an existing compare. The interrupt-safe forms mask before the queue checkpoint is read and restore the exact caller token only after publication and hardware programming (or fail-closed refusal) complete.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        CPU-time timer deadlines are driven by scheduler accounting transitions, which are exactly the operations that can race a comparator interrupt on the same CPU. The earlier helpers only wrote the deadline center, leaving every caller to keep publication and comparator repair atomic by hand; a missed repair could leave a running process timer with no architectural retest or preserve a compare after the process clock stopped. Making conversion, publication and replanning one operation preserves TS-056 and TS-058 at the package boundary and keeps missing accounting evidence visible as uncertainty rather than a dropped deadline. Tests: `DeepCPUAccountingTests` mutation/replan, stopped-clock, wrong-domain, uncertainty and interrupt-ordering cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 190, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
