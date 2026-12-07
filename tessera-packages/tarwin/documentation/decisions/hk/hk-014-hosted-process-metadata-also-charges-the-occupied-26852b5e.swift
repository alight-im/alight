import DocKit

/// DocKit conversion of `HK-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-014 — Hosted process metadata also charges the occupied JobMember slot directly to its live process.", path: "tarwin/decisions/hk/hk-014-hosted-process-metadata-also-charges-the-occupied-26852b5e")
enum DecisionHK014HostedProcessMetadataAlsoChargesThe26852B5E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted process metadata also charges the occupied `JobMember` slot directly to its live process. The slot is allocated from the fixed job-member table when process execution attaches to the job tree and remains immutable process metadata until termination; it cannot move through handles or IPC. Unused global member capacity remains kernel slack, and job-tree node ownership is audited separately because job lifetime is policy- and membership-dependent rather than simple handle ownership.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes kernel memory in process footprint and §14.5 says kernel memory is charged on whose behalf it is allocated, but the spec does not enumerate the hosted job-member record. Direct process ownership is exact for this slot because process creation necessarily occupies it and process termination releases the same membership; charging it to a movable job handle or minting job would reproduce creator-owner accounting rather than memory reclaimed with the process.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 997, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
