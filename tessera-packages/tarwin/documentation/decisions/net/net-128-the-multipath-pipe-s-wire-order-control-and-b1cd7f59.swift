import DocKit

/// DocKit conversion of `NET-128` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-128 — The multipath pipe's wire-order control and address-echo queues are fixed owner-supplied memory.", path: "tarwin/decisions/net/net-128-the-multipath-pipe-s-wire-order-control-and-b1cd7f59")
enum DecisionNET128TheMultipathPipeSWireOrderB1CD7F59 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The multipath pipe's wire-order control and address-echo queues are fixed owner-supplied memory. `MpControlQueue` stores typed control events directly in owner words, with addresses, removal identifier sets and reset/fail/fast-close/priority facts bit-packed rather than held in a growing enum array; `MpAddressEchoQueue` stores bounded ADD_ADDR echo bodies, deduplicates an identical obligation without moving it and drops the first echo only after a subflow accepts that write. Before consuming peer control evidence the pipe conservatively reserves the control and echo slots that evidence can require; without room the evidence remains in the subflow rings, data acknowledgment is synchronized and input returns. Fast-close and infinite fallback end multipath address operation and clear echo obligations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Control bytes already accepted from the peer are wire evidence, not disposable host input. Draining them before proving destination capacity made fixed-memory conversion lossy or reordering exactly where backpressure had to be represented. Typed fixed FIFOs preserve wire order without unbounded growth; admission-before-destructive-input makes a full pipe composition backpressure rather than silent loss, while echo removal only after acceptance keeps egress refusal retryable. Tests: `MpControl` behavior and allocation-free compilation for the three kernel targets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 15, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
