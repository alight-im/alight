import DocKit

/// DocKit conversion of `EX-130` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-130 — In the JobPolicy wire record a zero maxThreads or maxHandlesPerProcess states no width.", path: "tarwin/decisions/ex/ex-130-in-the-jobpolicy-wire-record-a-zero-maxthreads-769b1cf8")
enum DecisionEX130InTheJobpolicyWireRecordA769B1CF8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        In the `JobPolicy` wire record a zero `maxThreads` or `maxHandlesPerProcess` states no width. `Job.create` then gives the new job the default (`ThreadLayout.defaultPerProcess`, `HandleLayout.defaultSlots`), or its parent's width where that is narrower; `Job.setPolicy` keeps the job's current width. A nonzero width is a stated policy and is accepted up to the parent's width, which the root job holds at the architectural maximum.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §32 and §9.3.3 give both limits a default that "job policy" may raise, but LibTessera's `JobPolicy` marks only `memoryLimit` and `cpuShare` as "0 = inherit" and a child policy may only tighten. Reading zero as "zero threads" made a job that can run nothing and left the default with no place to apply; reading it as "unstated" gives the default a mechanism without letting any job exceed an ancestor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 920, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
