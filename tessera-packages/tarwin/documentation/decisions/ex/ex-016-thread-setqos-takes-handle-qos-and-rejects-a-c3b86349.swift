import DocKit

/// DocKit conversion of `EX-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-016 — Thread.setQos takes (handle, qos) and rejects a qos above 5 as InvalidArgument…", path: "tarwin/decisions/ex/ex-016-thread-setqos-takes-handle-qos-and-rejects-a-c3b86349")
enum DecisionEX016ThreadSetqosTakesHandleQosAndC3B86349 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Thread.setQos` takes (handle, qos) and rejects a qos above 5 as InvalidArgument; `Thread.setRealtime` takes (handle, period, computation, constraint) inline in registers, since RealtimePolicy is three 8-byte durations, and rejects a zero period or computation > constraint > period. Both require Manage; the job cap, the realtime entitlement and safe-point kill delivery are enforced inside the kernel boundary.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes the type layouts but not the wire shape; three words fit in registers, so no user-memory round trip is needed. Value validation precedes handle validation, matching the wire-shape-first convention.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 698, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
