import DocKit

/// DocKit conversion of `AR-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-007 — rv64 initial user frames set UXL=64, SPIE=1, SPP=0 and FS=Initial.", path: "tarwin/decisions/ar/ar-007-rv64-initial-user-frames-set-uxl-64-spie-fe88f941")
enum DecisionAR007Rv64InitialUserFramesSetUxlFE88F941 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 initial user frames set UXL=64, SPIE=1, SPP=0 and FS=Initial. The architecture-port `sstatus` constants use the privileged-architecture field positions: VS at bits 10:9, FS at bits 14:13 and XS at bits 16:15.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The specification requires complete initial architectural state but does not spell out the initial `sstatus` encoding. SPIE is required because SRET copies SPIE into SIE; FS=Initial matches the zero floating-point state the frame restores. Correcting the field positions prevents the port from accidentally labeling the FS field as a hypervisor VS field.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1323, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
