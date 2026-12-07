import DocKit

/// DocKit conversion of `HV-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-032 — A refused device-assignment installation is unwound before assignDevice answers: the…", path: "tarwin/decisions/hv/hv-032-a-refused-device-assignment-installation-is-unwound-before-d771602c")
enum DecisionHV032ARefusedDeviceAssignmentInstallationIsD771602C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A refused device-assignment installation is unwound before `assignDevice` answers: the reverse teardown removes MMIO isolation, posted-interrupt routing, nested DMA translation and the lease in that order. The failing step itself is required to publish nothing. If a teardown step also fails, teardown stops there and the slot remains owned in exactly that partial state, never active, until `release` or final object teardown finishes the same reverse order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.5 requires assignment to give translated DMA, posted interrupts and isolated MMIO together; it does not say how a backend failure is represented. Automatic rollback is the only outcome in which a failed call publishes no partial device access. Stopping rollback at a failed teardown step, rather than skipping it, preserves isolation ordering and keeps ownership visible enough for a later retry instead of losing resources.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1582, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
