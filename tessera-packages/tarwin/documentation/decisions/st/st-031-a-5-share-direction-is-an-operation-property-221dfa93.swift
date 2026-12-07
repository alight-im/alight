import DocKit

/// DocKit conversion of `ST-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-031 — A.5 share direction is an operation property: lookup/create/symbolic-link and xattr…", path: "tarwin/decisions/st/st-031-a-5-share-direction-is-an-operation-property-221dfa93")
enum DecisionST031A5ShareDirectionIsAn221DFA93 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A.5 share direction is an operation property: lookup/create/symbolic-link and xattr reads require both input and output shares; metadata, data, directory, link-target and filesystem-statistics reads consume no input; writes, mutations and xattr removal produce no output; flush/sync use neither share. Zero-length read/write and watch shares are optional. A wire record or channel submission violating that shape is malformed before capability resolution or publication, and only operations marked output-producing may use output bytes as their produced-count ceiling.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.5 gives ring operations but does not name their exact input/output share directions. Without this boundary, a request could hand a server writable output memory for flush/write or unnecessary input memory for pure reads even when the server never uses it, violating request-exclusive least-capability grants. Requiring directional consistency at decode and submission prevents publication rather than depending on every server to reject the same malformed shapes, while the direction table also fixes which byte count ST-029 may report.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1389, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
