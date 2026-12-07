import DocKit

/// DocKit conversion of `IP-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-099 — Oversized payload planning in tarwin-ipc/large uses one page-granular Memory object for…", path: "tarwin/decisions/ip/ip-099-oversized-payload-planning-in-tarwin-ipc-large-uses-0c93fc79")
enum DecisionIP099OversizedPayloadPlanningInTarwinIpc0C93FC79 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Oversized payload planning in `tarwin-ipc/large` uses one page-granular Memory object for the whole payload and treats a payload above Tarwin's 2^46-byte Memory-object limit as unrepresentable rather than splitting it across a hidden handle vector or truncating it into a channel message. `LargeMessageWritePlan` carries exact copy, copy-on-write page geometry, Memory-object geometry or that unrepresentable outcome; capture-table planning covers every queue slot because every queued message may independently be a copy-on-write transfer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera section 10.1 says larger payloads travel as a Memory handle (singular) and Tarwin section 32 caps a Memory object at 2^46 bytes, but neither defines a multi-object large-payload wire format. Inventing one inside the kernel transport would violate the rule that oversized carriage is not a hidden secondary channel format. The exact one-object limit follows the object-size contract; a protocol that needs a larger transfer must name its own representation above the raw channel transport. Fixed capture-table sizing follows the kernel's bounded-storage rule: a smaller table would make an otherwise legal queued message fail with internal exhaustion under a reproducible worst case. Tests: `TarwinIPCLargeTests` memory-object geometry, combined-call serialization, unread-capture close release and bounded planning behavior.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3008, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
