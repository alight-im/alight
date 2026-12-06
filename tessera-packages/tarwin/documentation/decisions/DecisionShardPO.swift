import DocKit

/// Navigation for the `PO` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "PO decision shard", path: "tarwin/decisions/shards/po")
enum DecisionShardPO {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("PO decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links the single Tarwin implementation decision page whose identifier prefix is PO.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "PO-001", destination: "doc:tarwin/decisions/po/po-001-register-wake-sources-only-against-resolved-owner-process-d1b6071b").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
