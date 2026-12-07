import DocKit

/// DocKit conversion of `LT-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-051 — DeviceRoot node and event records are decoded in place from fixed stack scratch, and a…", path: "tarwin/decisions/lt/lt-051-deviceroot-node-and-event-records-are-decoded-in-2ad80c7a")
enum DecisionLT051DevicerootNodeAndEventRecordsAre2AD80C7A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        DeviceRoot node and event records are decoded in place from fixed stack scratch, and a node's apertures are `DeviceRootApertures`: a count plus inline storage for the wire's sixteen possible entries. The public reader indexes them like a bounded collection; there is no Swift array anywhere in the device bank's record path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel's record format already bounds a node to sixteen MMIO apertures, while LibTessera is required to build as Embedded Swift with allocation forbidden. A Swift array is therefore not an implementation detail but a violation of the library profile. Fixed inline storage costs no more than the record itself, keeps malformed kernel state (`BadState`) distinct from user input, and gives callers exact count/index behavior without hiding an allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2223, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
