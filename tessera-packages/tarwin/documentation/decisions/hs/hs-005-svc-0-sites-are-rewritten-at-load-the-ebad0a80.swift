import DocKit

/// DocKit conversion of `HS-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-005 — svc #0 sites are rewritten at load.", path: "tarwin/decisions/hs/hs-005-svc-0-sites-are-rewritten-at-load-the-ebad0a80")
enum DecisionHS005Svc0SitesAreRewrittenAtEBAD0A80 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `svc #0` sites are rewritten at load. The loader reads the image's trap-site table (TVISA.md section 17.10) and patches each site to a branch to the gate stub before code is made executable. A `svc` not in the table raises SIGSYS in the task; the task host treats it as a Tarwin fatal exception (section 11.4), never as a system call.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 553, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
