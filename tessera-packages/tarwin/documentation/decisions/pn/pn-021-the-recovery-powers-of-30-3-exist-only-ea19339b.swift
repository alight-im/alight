import DocKit

/// DocKit conversion of `PN-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-021 — The recovery powers of §30.3 exist only in a session created by a kernel booted from…", path: "tarwin/decisions/pn/pn-021-the-recovery-powers-of-30-3-exist-only-ea19339b")
enum DecisionPN021TheRecoveryPowersOf303EA19339B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The recovery powers of §30.3 exist only in a session created by a kernel booted from the recovery boot set (boot information block slot 2).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A normal boot must not be able to erase the device or rewrite slots through these paths.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2785, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
