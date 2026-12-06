import DocKit

/// Navigation for the `TCP` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "TCP decision shard", path: "tarwin/decisions/shards/tcp")
enum DecisionShardTCP {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("TCP decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links the single Tarwin implementation decision page whose identifier prefix is TCP.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "TCP-001", destination: "doc:tarwin/decisions/tcp/tcp-001-tarwin-net-tcp-is-a-storage-owning-caller-a258611f").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
