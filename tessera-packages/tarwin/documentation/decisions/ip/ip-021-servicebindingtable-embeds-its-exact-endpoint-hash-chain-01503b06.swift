import DocKit

/// DocKit conversion of `IP-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-021 — ServiceBindingTable embeds its exact endpoint hash chain and free list in the fixed binding slots.", path: "tarwin/decisions/ip/ip-021-servicebindingtable-embeds-its-exact-endpoint-hash-chain-01503b06")
enum DecisionIP021ServicebindingtableEmbedsItsExactEndpointHash01503B06 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ServiceBindingTable` embeds its exact endpoint hash chain and free list in the fixed binding slots. Bucket heads are metadata independent of the payload occupying the same slot, unbinding unlinks before private-object destruction, and slot reuse cannot resurrect a chain link.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-012 fixes private Service object lifetime but not lookup representation. Service receive/call resolution is a hot synchronous-IPC operation, so scanning lower binding slots would make cost grow with unrelated services; the same embedded-chain shape as the waiter registry keeps lookup allocation-free and independent of table population.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1398, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
