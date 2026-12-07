import DocKit

/// DocKit conversion of `BO-117` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-117 — X64InitSipiSipiTransaction is the composition-owned universal x64 doorbell.", path: "tarwin/decisions/bo/bo-117-x64initsipisipitransaction-is-the-composition-owned-d7a2e638")
enum DecisionBO117X64initsipisipitransactionIsTheCompositionOwnedD7A2E638 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `X64InitSipiSipiTransaction` is the composition-owned universal x64 doorbell. It validates the inventory request's encodable non-broadcast x2APIC identity and the nonzero page-aligned below-1-MiB copied trampoline before any write, publishes the already written transition fields across a release fence, then issues exactly INIT, a ten-millisecond wait, SIPI, a two-hundred-microsecond wait and a second SIPI through architecture-supplied atomic x2APIC command-write and monotonic-delay primitives. The INIT command is the physical level-triggered asserted form, both SIPIs carry the trampoline's startup-frame vector to the same explicit destination, and the sequence returns immediately after the second SIPI because delivery is processor-online evidence rather than a doorbell acknowledgment. Validation failure changes no machine state and an issued sequence is never retried speculatively: the one-shot startup controller remains the authority that prevents a second start of the same processor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 requires exact processor startup evidence, while INIT-SIPI-SIPI is a live architectural command sequence with no acknowledgement or cancellation. Total validation before the first write keeps malformed transition evidence out of the machine; the architected waits and release ordering make the sequence exact rather than a host timing approximation, and returning after the second SIPI keeps ownership of the startup verdict in the one-shot controller that can tell a processor entering kernel code from a doorbell merely accepted by the local APIC. Tests: `X64InitSipiSipiTransactionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 204, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
