import DocKit

/// DocKit conversion of `PD-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-008 — The xHCI driver treats the controller as untrusted: capability offsets are checked…", path: "tarwin/decisions/pd/pd-008-the-xhci-driver-treats-the-controller-as-untrusted-4c21e897")
enum DecisionPD008TheXhciDriverTreatsTheController4C21E897 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The xHCI driver treats the controller as untrusted: capability offsets are checked against the register block before use, and an event naming a slot, endpoint or TRB the driver did not issue is ignored. A command or waited transfer has a bounded wait (5 s by default); a timed-out transfer is stopped and taken back, a timed-out command is `deviceNotResponding`, and a host-system or host-controller error ends the driver with a hardware error.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19 puts device memory and registers outside the trusted base; the xHCI specification gives no command timeout. Indexing with device-supplied values or waiting forever would let a faulty controller trap or hang its driver.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2324, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
