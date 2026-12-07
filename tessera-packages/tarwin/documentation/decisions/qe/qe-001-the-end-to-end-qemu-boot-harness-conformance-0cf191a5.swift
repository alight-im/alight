import DocKit

/// DocKit conversion of `QE-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-001 — The end-to-end QEMU boot harness (conformance/e2e) places every boot on one ordered…", path: "tarwin/decisions/qe/qe-001-the-end-to-end-qemu-boot-harness-conformance-0cf191a5")
enum DecisionQE001TheEndToEndQemuBoot0CF191A5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The end-to-end QEMU boot harness (`conformance/e2e`) places every boot on one ordered stage ladder taken from sections 6.1, 6.2 and 6.6 and records, per architecture and firmware configuration, the last stage reached, the first stage not reached and the reasons, in `boundaries.tsv`. A run fails when a boot stops anywhere other than recorded, earlier or later.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6 fixes the chain's order but not how partial progress is reported. A recorded boundary makes a regression and an unrecorded advance equally visible while subsystems land.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2307, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
