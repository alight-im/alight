import DocKit

/// Navigation for the `BR` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "BR decision shard", path: "tarwin/decisions/shards/br")
enum DecisionShardBR {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("BR decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links the single Tarwin implementation decision page whose identifier prefix is BR.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "BR-001", destination: "doc:tarwin/decisions/br/br-001-boot-resource-creation-is-one-atomic-fixed-population-6b71d653").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
