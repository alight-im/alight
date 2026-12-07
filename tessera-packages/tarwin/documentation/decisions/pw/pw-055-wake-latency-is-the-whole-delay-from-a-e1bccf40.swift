import DocKit

/// DocKit conversion of `PW-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-055 — Wake latency is the whole delay from a wake event to running code.", path: "tarwin/decisions/pw/pw-055-wake-latency-is-the-whole-delay-from-a-e1bccf40")
enum DecisionPW055WakeLatencyIsTheWholeDelayE1BCCF40 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wake latency is the whole delay from a wake event to running code. From devicetree it is `wakeup-latency-us` when present, otherwise entry plus exit latency, and the entry latency is never taken as more than it; `_LPI` and `_CST` state one latency, taken as the wake latency with no separate entry part. `_CST` states no residency: it is the latency times a board-supplied factor with no kernel default. A C1 state keeps the local timer; C2 and C3 stop it unless the board reports a timer that always runs. Context loss is read from the entry parameter: PSCI state-type bit (30 in the extended format, 16 in the original), SBI suspend-type bit 31, any set `_LPI` context-lost flag; no C-state loses register context.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The three firmware forms give different fields for the same quantities and the governor (§12.7) needs one. Reading the fields as the firmware specifications define them and treating a single stated latency as all wake latency never lets a state be chosen under a tighter latency limit than it can meet. A residency invented by the kernel would be a tuning constant hidden in the kernel.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1839, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
