import DocKit

/// DocKit conversion of `AR-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-026 — rv64 memory-error disposition is a normalized platform-evidence boundary: because RVA23…", path: "tarwin/decisions/ar/ar-026-rv64-memory-error-disposition-is-a-normalized-platform-6be3be64")
enum DecisionAR026Rv64MemoryErrorDispositionIsA6BE3BE64 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 memory-error disposition is a normalized platform-evidence boundary: because RVA23 supplies no uniform architectural RAS record format, platform decoders reduce implementation reports to corrected or uncorrected severity, a system physical address and its granularity. Only granularity no coarser than one 4 KiB page may be charged or retired; coarser or absent location evidence is diagnostic for corrected errors and cannot prove user confinement for uncorrected errors.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.5 states the required memory-error action but no RVA23 mechanism defines how a hart learns the failing physical page. Inventing a CSR or bank format would contradict hardware that does not implement it. The normalized boundary preserves exact ownership and threshold semantics while leaving implementation-specific RAS decoding to the platform composition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1420, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
