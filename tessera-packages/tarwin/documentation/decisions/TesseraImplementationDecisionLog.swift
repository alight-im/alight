import DocKit

/// Context page for the DocKit conversion of the cross-cutting Tessera
/// implementation decision log.
///
/// Individual rows live in additive pages under the `tj` shard. The markdown
/// original remains canonical until the DocKit pipeline renders this tree
/// end-to-end; do not delete it yet.
@DocPage(title: "Tessera implementation decision log", path: "tarwin/decisions/tessera-log")
enum TesseraImplementationDecisionLog {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Tessera implementation decision log").docHeading(1).tocID("source-title")

        DocText(#"""
        This log uses the format of Tarwin Appendix B: what was chosen, and why the choice is the safe reading of a place the normative specification left open.
        """#)

        DocText("Conversion shape").docHeading(1).tocID("conversion-shape")

        DocText(#"""
        Each row of `docs/decisions.md` is converted to its own DocKit page in the `tj` shard. The pages preserve the decision and reason cells verbatim, including references to TRFS, the journal, swiftq, swiftqd, mount-incarnation tokens, transaction failure behavior, mutation epochs and capacity diagnosis.
        """#)
    }
}
