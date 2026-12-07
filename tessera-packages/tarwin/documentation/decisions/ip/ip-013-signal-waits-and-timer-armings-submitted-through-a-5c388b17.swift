import DocKit

/// DocKit conversion of `IP-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-013 — Signal waits and timer armings submitted through a port submission ring carry no…", path: "tarwin/decisions/ip/ip-013-signal-waits-and-timer-armings-submitted-through-a-5c388b17")
enum DecisionIP013SignalWaitsAndTimerArmingsSubmitted5C388B17 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Signal waits and timer armings submitted through a port submission ring carry no destination-port operand: the port whose ring carried the operation is the only possible completion destination, and the ring binding is its write authority. Source handles still resolve in the submitting process with exactly the synchronous-call type and right checks. Re-arming a timer replaces the old arming even when it targeted another port; cancellation in the ring port completes under its already-held queue lock, while cancellation in any other port goes through the normal port boundary.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 10.5 says waits and timers are written to port submission rings, but the public calls name an explicit destination port and section 10.5 does not say whether that operand is repeated in every record. Making the ring itself the destination is the narrowest capability rule: a process cannot use write access to one port to direct completions into another, and the fixed 64-byte record does not need a redundant destination word.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 689, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
