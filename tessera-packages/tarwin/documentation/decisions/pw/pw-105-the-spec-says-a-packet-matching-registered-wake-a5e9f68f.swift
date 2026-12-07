import DocKit

/// DocKit conversion of `PW-105` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-105 — The spec says a packet \"matching registered wake patterns\" is a wake source and does not say who matches it.", path: "tarwin/decisions/pw/pw-105-the-spec-says-a-packet-matching-registered-wake-a5e9f68f")
enum DecisionPW105TheSpecSaysAPacketMatchingA5E9F68F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The spec says a packet "matching registered wake patterns" is a wake source and does not say who matches it. A device that matches in hardware raises its wake interrupt. For a device that cannot, the kernel matches on its receive path: `WakeSourceRegistry` keeps the network patterns of each device in an intrusive chain under a device hash bucket (caller-pinned, a power of two, as the owner buckets are), and `matchPacket(device:token:…)` reads that chain only. The chain is ordered newest first and the first armed match is the wake's attribution; only patterns armed for the sleep whose token is given match, so a disabled, deselected or not yet armed pattern cannot wake the machine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2; AGENTS.md "Performance comes first"
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1889, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
