import DocKit

/// DocKit conversion of `PD-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-074 — A non-data request is a barrier in the byte stream: the driver executes it only after…", path: "tarwin/decisions/pd/pd-074-a-non-data-request-is-a-barrier-in-1250ea2b")
enum DecisionPD074ANonDataRequestIsA1250EA2B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A non-data request is a barrier in the byte stream: the driver executes it only after every byte written before it has been taken by the device, and reads nothing further from the client until it is answered. `drain` is the barrier with nothing to execute.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A client that changes the baud rate or raises a line after writing must know which bytes went out under which setting; the class has no ordering between the control and bulk pipes, so the driver provides it.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        DeviceKit.md 11.2; CDC PSTN 1.2 6.3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2570, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
