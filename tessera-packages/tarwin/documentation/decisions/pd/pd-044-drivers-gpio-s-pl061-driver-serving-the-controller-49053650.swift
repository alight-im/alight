import DocKit

/// DocKit conversion of `PD-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-044 — drivers/gpio's PL061 driver: serving the controller's interrupt masks every asking line…", path: "tarwin/decisions/pd/pd-044-drivers-gpio-s-pl061-driver-serving-the-controller-49053650")
enum DecisionPD044DriversGpioSPl061DriverServing49053650 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `drivers/gpio`'s PL061 driver: serving the controller's interrupt masks every asking line and clears its latch, then completes the controller's interrupt; the line is unmasked when its driver completes. For a level line the latch is cleared again before unmasking. Making a line an output writes the direction and then the level. Lines firmware drives are left as found at start. Suspend turns line interrupts off and nothing else; resume writes every register again. A line whose notification cannot be queued loses its interrupt. No moderation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Masking per line lets the controller's interrupt be completed without waiting for any device driver. QEMU's PL061 keeps a level interrupt latched after the level has gone until it is cleared, where the part's manual has the status follow the pin; clearing before unmasking is right for both, since a level that still holds shows again at once (found by running the driver on QEMU 6.2: without it a served device was notified once more). The controller drops a level written to an input, on QEMU and by the account of other drivers of the part, so the level cannot be set before the direction; the line shows its previous driven level between the two writes. The register map and that behaviour were written from memory and checked against QEMU's model only, not the part's manual or hardware.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2460, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
