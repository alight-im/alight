import DocKit

/// Navigation for the `PT` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "PT decision shard", path: "tarwin/decisions/shards/pt")
enum DecisionShardPT {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("PT decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 3 Tarwin implementation decision pages whose identifier prefix is PT.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "PT-005", destination: "doc:tarwin/decisions/pt/pt-005-an-explicit-process-termination-request-records-exactly-78492c7e").docListItem()

        DocLink(title: "PT-004", destination: "doc:tarwin/decisions/pt/pt-004-process-cleanup-has-an-explicit-memory-release-commit-3601d549").docListItem()

        DocLink(title: "PT-003", destination: "doc:tarwin/decisions/pt/pt-003-process-cleanup-publishes-the-process-object-s-terminated-4df93adf").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
