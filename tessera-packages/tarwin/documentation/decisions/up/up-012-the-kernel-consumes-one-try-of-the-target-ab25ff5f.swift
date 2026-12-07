import DocKit

/// DocKit conversion of `UP-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-012 — The kernel consumes one try of the target slot itself (TarwinBoot…", path: "tarwin/decisions/up/up-012-the-kernel-consumes-one-try-of-the-target-ab25ff5f")
enum DecisionUP012TheKernelConsumesOneTryOfAB25FF5F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel consumes one try of the target slot itself (TarwinBoot `selectProtectedBootSlot`, which must select the target) after the measurement and before DeviceKit quiesces devices.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.5 has `tarboot` decrement the counter before booting an unconfirmed slot; a soft reboot bypasses `tarboot`, and without the decrement a train that hangs after a soft reboot would never fall back. The write must happen while storage still answers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2098, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
