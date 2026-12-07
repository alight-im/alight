import DocKit

/// DocKit conversion of `NET-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-014 — Driverless loopback transmit is composed through the same bounded…", path: "tarwin/decisions/net/net-014-driverless-loopback-transmit-is-composed-through-the-same-bc070a19")
enum DecisionNET014DriverlessLoopbackTransmitIsComposedThroughBC070A19 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Driverless loopback transmit is composed through the same bounded departure-time/per-flow fair queue shape as a ring-backed interface: sixteen maximum-link-MTU copy slots, sixty-four packet slots and sixty-four flows, with due frames drained into same-pass input reinjection. The interface queue exposes the earliest unpublished head departure as the network task wake deadline. Loopback registrations cannot declare hardware offloads, and the legacy direct worker constructor ignores contradictory offload bits rather than treating them as device evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.5 applies fair queuing and pacing to each interface and §21.6 requires low-latency loopback, but does not define the driverless loopback queue shape. Bounded copy staging preserves backpressure and kernel-memory limits; same-pass draining applies only after a packet is due, so latency does not become an unqueued concurrency violation. Because loopback has no device, accepting offload claims would falsely move checksum or segmentation authority out of software validation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 580, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
