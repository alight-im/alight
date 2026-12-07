import DocKit

/// DocKit conversion of `FZ-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-019 — The PCI harness (pci-config) gives probePciFunction a device model that records every…", path: "tarwin/decisions/fz/fz-019-the-pci-harness-pci-config-gives-probepcifunction-a-5add6c06")
enum DecisionFZ019ThePciHarnessPciConfigGives5ADD6C06 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The PCI harness (`pci-config`) gives `probePciFunction` a device model that records every access and holds it to these points: aligned words below 0x1000 of the probed function; writes only to the command word, the header type's base address registers and the control word after an ACS header; command bits other than the two decode enables unchanged; zeros in the status half; a base address register written with all ones or its first value, and only while decode is off; every register but ACS control equal to its first value afterwards. A model with registers that change on each read is held to the access rules alone. Bus, device and function numbers stay within 8, 5 and 3 bits, and a parent index is below its child's, as the interface states.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.1 has the kernel enumerate functions that hot-plug brings from outside; on ECAM an access past 0x1000 lands in another function, and a stray write to a live device is not recoverable. The value rules are the PCI Local Bus 3.0 section 6.2.5.1 sizing procedure.
        """#)

        DocText("Evidence references").docHeading(1).tocID("evidence-references-1")

        DocMarkdown(#"""
        `conformance/fuzz/Sources/FirmwareFuzz/PciConfigFuzz.swift`
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2421, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
