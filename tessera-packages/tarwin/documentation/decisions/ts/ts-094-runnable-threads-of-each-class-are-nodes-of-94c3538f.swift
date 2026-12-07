import DocKit

/// DocKit conversion of `TS-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-094 — Runnable threads of each class are nodes of one intrusive height-balanced tree ordered…", path: "tarwin/decisions/ts/ts-094-runnable-threads-of-each-class-are-nodes-of-94c3538f")
enum DecisionTS094RunnableThreadsOfEachClassAre94C3538F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Runnable threads of each class are nodes of one intrusive height-balanced tree ordered by (virtual deadline, thread id), each node carrying the least virtual start of its subtree; the Deadline class orders by (absolute deadline, thread id). Dispatch descends once to the eligible thread with the earliest virtual deadline, or to the least start when none is eligible. Removal never reads the departing key, so keys change first and the node is reinserted. This supersedes the eligible and ineligible heaps of TS-076 and the candidate scans of TS-080. Measured in a release build at 64 residents against the heaps it replaces: dispatch 47 against 76 ns, next slice end 33 against 462 ns, migration candidate 257 against 1,059 ns, block-and-wake 231 against 102 ns, QoS propagation about 210 against 70 ns; at 65,536 residents every operation stays under about 1 µs where the heaps could not hold the threads.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Eligibility changes with the class clock, so two heaps needed entries moved between them as the clock advanced and a scan to find later candidates; one augmented tree answers the §12.2 pick, the next-eligible time and ordered migration candidates in logarithmic time at the §32 thread limits. The block-and-wake and propagation paths pay roughly 130 ns more at small queues for that, far inside the §12.11 wake-up budget.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1605, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
