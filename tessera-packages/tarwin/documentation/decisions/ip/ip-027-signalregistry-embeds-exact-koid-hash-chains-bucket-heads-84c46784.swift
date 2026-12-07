import DocKit

/// DocKit conversion of `IP-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-027 — SignalRegistry embeds exact-KOID hash chains, bucket heads and a free list in its fixed object-entry slots.", path: "tarwin/decisions/ip/ip-027-signalregistry-embeds-exact-koid-hash-chains-bucket-heads-84c46784")
enum DecisionIP027SignalregistryEmbedsExactKoidHashChains84C46784 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `SignalRegistry` embeds exact-KOID hash chains, bucket heads and a free list in its fixed object-entry slots. Bucket metadata survives while the payload slot is free, first-use vending pops the free list, and every observer-list release unlinks before pushing the slot back. Object destruction and signal-change lookup therefore inspect only one exact-match chain rather than unrelated registry capacity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Object.waitAsync evaluation is on the signal path for channels, events, ports and jobs. The prior registry scanned every object slot on lookup and first use, making completion posting slower as unrelated watched objects accumulated. Boot-unique KOIDs are kernel-controlled rather than attacker-controlled byte strings, so mixed exact-match chains are the smallest fixed-memory index consistent with the no-implicit-allocation rule; per-object observer slots remain unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1404, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
