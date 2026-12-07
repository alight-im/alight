import DocKit

/// DocKit conversion of `PW-106` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-106 — PacketWakeWatch is the per-device switch of that matching: one atomic word holding the…", path: "tarwin/decisions/pw/pw-106-packetwakewatch-is-the-per-device-switch-of-that-dfe25a52")
enum DecisionPW106PacketwakewatchIsThePerDeviceSwitchDFE25A52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PacketWakeWatch` is the per-device switch of that matching: one atomic word holding the token of the sleep being watched, zero while the machine runs, so a received packet costs one load outside a sleep. The sleep path opens it after the device's patterns are armed and closes it at disarm. A packet that matches signals the `WakeGate` with cause `networkPattern`; a packet arriving after the sleep has its wake is not matched. A wake never consumes the packet: it goes on to the network stack. `WakePattern.matches(count:byteAt:)` reads only the bytes the mask makes significant, so a packet in a ring or a buffer chain is matched in place.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1890, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
