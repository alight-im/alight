import DocKit

/// DocKit conversion of `PW-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-053 — A device's wake source (an interrupt or a network pattern) is registered through…", path: "tarwin/decisions/pw/pw-053-a-device-s-wake-source-an-interrupt-or-4473e0c5")
enum DecisionPW053ADeviceSWakeSourceAn4473E0C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A device's wake source (an interrupt or a network pattern) is registered through `registerDeviceSource`, which accepts it only for a device the registry holds and marks wake-capable. Timers are not device sources and keep the existing path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.2: "interrupts from devices DeviceKit marks wake-capable". The registry's `wakeCapable` is where DeviceKit's mark reaches the kernel.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1837, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
