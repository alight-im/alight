import DocKit

/// Navigation for the `EN` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "EN decision shard", path: "tarwin/decisions/shards/en")
enum DecisionShardEN {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("EN decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 2 Tarwin implementation decision pages whose identifier prefix is EN.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "EN-101", destination: "doc:tarwin/decisions/en/en-101-energy-placement-class-identity-compares-normalized-97defbf3").docListItem()

        DocLink(title: "EN-102", destination: "doc:tarwin/decisions/en/en-102-board-indexed-energy-placement-compares-at-most-a-32ad1a16").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
