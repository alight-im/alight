import DocKit

/// DocKit conversion of `IP-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "IP-064 — BlockingChannelCall.start, ActiveServiceCalls.submitTracked and…", path: "tarwin/decisions/ip/ip-064-blockingchannelcall-start-activeservicecalls-submittracked-f0e46a46")
enum DecisionIP064BlockingchannelcallStartActiveservicecallsSubmittrackedF0E46A46 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        `BlockingChannelCall.start`, `ActiveServiceCalls.submitTracked` and `ServiceWaiters.submitCall` take `direct:`; with false the request takes the ordered channel path even when a receiver is parked on the caller's CPU, and that receiver is woken. `KernelServiceSpace` passes false when the donation directory has no room.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        The channel path is always a valid delivery (§16.4 rule 3 names it for larger messages), so the call degrades to a queued call instead of failing. Which tables are held is IP-065.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1794, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
