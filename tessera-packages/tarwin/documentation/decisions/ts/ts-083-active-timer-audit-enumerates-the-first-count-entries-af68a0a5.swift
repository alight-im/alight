import DocKit

/// DocKit conversion of `TS-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-083 — Active-timer audit enumerates the first count entries of the deadline heap, whose…", path: "tarwin/decisions/ts/ts-083-active-timer-audit-enumerates-the-first-count-entries-af68a0a5")
enum DecisionTS083ActiveTimerAuditEnumeratesTheFirstAF68A0A5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Active-timer audit enumerates the first `count` entries of the deadline heap, whose prefix is exactly the live timer set in heap order. It never scans caller-pinned empty backing capacity, and the enumeration order carries no firing-order meaning.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 requires bounded one-shot timer queues but does not specify ownership audit indexing. Scanning all 65,536 possible slots to visit a handful of live timers makes teardown and audit cost depend on capacity rather than data, violating Tarwin's performance rule. The deadline heap already maintains the exact live permutation for delivery, so its prefix is the fixed-storage index; adding parallel links would duplicate truth and create a new failure mode.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1444, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
