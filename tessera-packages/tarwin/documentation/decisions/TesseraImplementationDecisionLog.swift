import DocKit

/// Context page for the DocKit conversion of the cross-cutting Tessera
/// implementation decision log.
///
/// Individual rows live in additive pages under the `tj` shard. The markdown
/// original remains canonical until the coordinated markdown-retirement
/// migration; do not delete it yet.
@DocPage(title: "Tessera implementation decision log", path: "tarwin/decisions/tessera-log")
enum TesseraImplementationDecisionLog {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Tessera implementation decision log").docHeading(1).tocID("source-title")

        DocMarkdown(#"""
        This log uses the format of Tarwin Appendix B: what was chosen, and why the
        choice is the safe reading of a place the normative specification left open.
        """#)

        DocText("Conversion shape").docHeading(1).tocID("conversion-shape")

        DocText(#"""
        Each row of `docs/decisions.md` is converted to its own DocKit page in the `tj` shard. The pages preserve the decision and reason cells verbatim, including every evidence and test reference those cells carry; this context does not restate or compress their content.
        """#)

        DocText("Conversion integrity").docHeading(1).tocID("conversion-integrity")

        DocText(#"""
        The conversion-integrity page records the fidelity rules, digest scheme, repeatable render gate and verification evidence for this log together with the larger Tarwin ledger; it does not replace the nine row pages.
        """#)

        DocLink(title: "Decision ledger conversion integrity", destination: "doc:tarwin/decisions/conversion-integrity").docListItem()

        DocText("Implementation evidence").docHeading(1).tocID("implementation-evidence")

        DocText(#"""
        The evidence atlas is conversion-authored orientation rather than ledger text. It maps each TJ decision page to the implementation contract points and behavioral tests that currently exercise it, while explicitly preserving the row pages as the only source-derived decision text.
        """#)

        DocLink(title: "Tessera decision implementation evidence atlas", destination: "doc:tarwin/decisions/tessera-evidence").docListItem()

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocText(#"""
        Row navigation belongs to the TJ shard page. Its labels are only the ledger identifiers; the full decision and reason text lives on each linked row page and is not summarised in either navigation page. Keeping the row sequence only in the shard means a later TJ row is a new row page plus one edit to its small shard navigation, never an edit to this stable context.
        """#)

        DocLink(title: "TJ shard navigation", destination: "doc:tarwin/decisions/shards/tj").docListItem()

        DocText(#"""
        Every row page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each filename are the leading eight digits of the SHA-256 digest of the raw markdown row bytes excluding the line terminator, so a later source edit is distinguishable from the row that was converted.
        """#)
    }
}
