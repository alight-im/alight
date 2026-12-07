import DocKit

/// DocKit conversion of `ST-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-045 — Two ordering exceptions to block QoS admission.", path: "tarwin/decisions/st/st-045-two-ordering-exceptions-to-block-qos-admission-a-fd41f4da")
enum DecisionST045TwoOrderingExceptionsToBlockQosFD41F4DA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Two ordering exceptions to block QoS admission. A replay after a driver restart is exempt from the one-low-request limit, the Background throttle and the Background lane reservation: replays leave strictly in acceptance order. A Background operation that a later scheduled operation waits on (overlapping range, a later flush, or, for a flush, anything later) is exempt from the Background throttle.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.6 keeps unfinished block requests "in order" and resubmits them; section 20.2 throttles Background while foreground I/O is pending. Applied literally together with ordering, a throttled Background replay at the head of the replay order, or a throttled Background write that a foreground read overlaps, is never issued while the foreground work behind it stays pending, and that pending work is what keeps the throttle on: the device stalls permanently. Ordering is the correctness rule, the throttle a share target, so the throttle yields.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1652, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
