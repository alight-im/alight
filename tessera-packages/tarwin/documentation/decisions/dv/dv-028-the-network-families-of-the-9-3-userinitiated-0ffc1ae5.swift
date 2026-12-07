import DocKit

/// DocKit conversion of `DV-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-028 — The network families of the §9.3 UserInitiated ceiling are NetworkInterface, Wifi and Cellular.", path: "tarwin/decisions/dv/dv-028-the-network-families-of-the-9-3-userinitiated-0ffc1ae5")
enum DecisionDV028TheNetworkFamiliesOfThe90FFC1AE5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The network families of the §9.3 UserInitiated ceiling are `NetworkInterface`, `Wifi` and `Cellular`. A driver offering several families receives the highest ceiling any of them requires (UserInteractive above UserInitiated above Utility), and an empty or unrecognized family list is Utility. The Deadline-class permission is evaluated over the same offered-family list, true exactly when `Audio` or `Display` is present.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §9.3 names "network" without enumerating link-specific families and does not define composition for multi-family drivers. Wi-Fi and cellular drivers carry network traffic with the same latency sensitivity as Ethernet, so excluding them would contradict the ceiling's purpose; the maximum is the only composition that never leaves an interactive family's work at a utility ceiling.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1136, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
