import DocKit

/// DocKit conversion of `PN-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-003 — A kernel trap site whose number is not a section 35 panic code panics as TARWIN-P0001…", path: "tarwin/decisions/pn/pn-003-a-kernel-trap-site-whose-number-is-not-6b776b02")
enum DecisionPN003AKernelTrapSiteWhoseNumber6B776B02 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A kernel trap site whose number is not a section 35 panic code panics as `TARWIN-P0001`, with the number kept in the cause. A lock-order cycle reported on a release image also panics as `TARWIN-P0001`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §35 defines `TARWIN-P0004` for debug images only, and release images build no lock-order validator; an impossible report or a damaged trap-site table is itself an unexpected kernel fault. Refusing to panic would be the unsafe choice.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2767, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
