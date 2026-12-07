import DocKit

/// DocKit conversion of `HS-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-015 — Swift profiles follow Tarwin.md section 8.1: the gate stub and task-host entry are…", path: "tarwin/decisions/hs/hs-015-swift-profiles-follow-tarwin-md-section-8-1-771fd870")
enum DecisionHS015SwiftProfilesFollowTarwinMdSection771FD870 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swift profiles follow Tarwin.md section 8.1: the gate stub and task-host entry are non-allocating Embedded Swift; the task host is Embedded Swift; `tarwind`, the hosted drivers and Tessera.app are regular Swift.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 563, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
