import DocKit

/// DocKit conversion of `HS-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-008 — Every task runs under a generated sandbox_init profile: no file system, no network, no…", path: "tarwin/decisions/hs/hs-008-every-task-runs-under-a-generated-sandbox-init-7b31129d")
enum DecisionHS008EveryTaskRunsUnderAGenerated7B31129D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every task runs under a generated `sandbox_init` profile: no file system, no network, no Mach lookups except `tarwind`'s service, no `fork`/`exec`. All authority arrives as handles from `tarwind`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 556, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
