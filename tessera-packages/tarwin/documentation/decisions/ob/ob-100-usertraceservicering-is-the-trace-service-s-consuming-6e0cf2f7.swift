import DocKit

/// DocKit conversion of `OB-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-100 — UserTraceServiceRing is the trace service's consuming composition boundary of a canonical user trace ring.", path: "tarwin/decisions/ob/ob-100-usertraceservicering-is-the-trace-service-s-consuming-6e0cf2f7")
enum DecisionOB100UsertraceserviceringIsTheTraceServiceS6E0CF2F7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UserTraceServiceRing` is the trace service's consuming composition boundary of a canonical user trace ring. It binds the untrusted shared-memory view to the drain cursor, initializes that cursor from the ring's published tail (so a replacement service never replays records its predecessor released), and performs every step through one operation that validates and delivers a stable record snapshot before publishing the tail. It owns no mapping, allocation or thread association.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-091 required replacement services to resume from the shared tail and validation/backpressure to precede tail release, but the view and drain were otherwise separate values every service had to wire together correctly. A wrong initial cursor or mismatched release operation is not visible as a type error yet destroys or replays evidence. The composed end makes the canonical behavior the direct interface while leaving mapping lifetime and thread identity to the service and kernel. The behavioral test proves backpressure leaves both cursors unmoved, a replacement starts at the published tail, and the ring then reports empty; the scale benchmark measures composed steps on 64-record and 65,536-record rings after 20,000 records of history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2904, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
