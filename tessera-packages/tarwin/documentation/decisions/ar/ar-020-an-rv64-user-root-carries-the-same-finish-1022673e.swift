import DocKit

/// DocKit conversion of `AR-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-020 — An rv64 user root carries the same finish-time kernel-half requirement as x64…", path: "tarwin/decisions/ar/ar-020-an-rv64-user-root-carries-the-same-finish-1022673e")
enum DecisionAR020AnRv64UserRootCarriesThe1022673E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An rv64 user root carries the same finish-time kernel-half requirement as x64: successful one-shot import of the frozen upper-half template is recorded in the root and is required before the root can be consumed for SATP activation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        rv64 likewise keeps one SATP root across the user/supervisor boundary. SRET may use only the user half, but the next trap enters `stvec` without an address-space change, so a missing kernel half is not an integration error that can be recovered from later. The finish gate makes the architectural invariant part of construction rather than relying on each process-creation call site.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1350, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
