import DocKit

/// DocKit conversion of `E2E-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "E2E-006 — The soft-reboot matrix row revalidates its probe-composition-not-production-chain…", path: "tarwin/decisions/e2e/e2e-006-the-soft-reboot-matrix-row-revalidates-its-probe-0d5323c8")
enum DecisionE2E006TheSoftRebootMatrixRowRevalidates0D5323C8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The soft-reboot matrix row revalidates its `probe-composition-not-production-chain` boundary before running the probe: while no non-comment line of the composed kernel's `build-kernel.sh` names a `tarwin-update/` module the probe remains the chain the tree has; when one does the row fails as `boundary-no-longer-exact`, and missing composition evidence is no verdict.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.4 rule 3 ultimately belongs to the production kernel, but section 6 does not say how a probe-only stage is represented. As in E2E-002, source-level capability evidence keeps a control probe from becoming a silent permanent substitute once another package integrates soft reboot; the probe itself still supplies pass/fail evidence only for the mechanism it boots.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2894, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
