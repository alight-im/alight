import DocKit

/// DocKit conversion of `PD-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-101 — GET_DEVICE_ID is sent with wValue the configuration's index (its value minus one, the…", path: "tarwin/decisions/pd/pd-101-get-device-id-is-sent-with-wvalue-the-b5d0cfbb")
enum DecisionPD101GetDeviceIdIsSentWithB5D0CFBB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        GET_DEVICE_ID is sent with wValue the configuration's index (its value minus one, the descriptors carrying no index), wIndex the interface in the high byte and the selected setting in the low byte, asking for 2048 bytes. The length prefix is read most significant byte first as the class says; a prefix that only fits the other way round is read that way, one larger than a full answer means the ID was cut at what was asked, and one that fits neither is ignored. A printer that stalls the request comes up with an empty identity; one that does not answer is not brought up.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2597, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
