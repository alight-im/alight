import DocKit

/// Navigation for the `TL` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "TL decision shard", path: "tarwin/decisions/shards/tl")
enum DecisionShardTL {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("TL decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 5 Tarwin implementation decision pages whose identifier prefix is TL.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "TL-001", destination: "doc:tarwin/decisions/tl/tl-001-task-lifecycle-composition-owns-a-fixed-capacity-koid-6fe54130").docListItem()

        DocLink(title: "TL-005", destination: "doc:tarwin/decisions/tl/tl-005-lifecyclemachine-is-the-native-call-machine-adapter-for-c4213b03").docListItem()

        DocLink(title: "TL-002", destination: "doc:tarwin/decisions/tl/tl-002-lifecycle-standing-kicks-are-level-state-work-not-dc4b194a").docListItem()

        DocLink(title: "TL-006", destination: "doc:tarwin/decisions/tl/tl-006-lifecycle-process-teardown-keeps-the-fixed-record-in-feb2a1de").docListItem()

        DocLink(title: "TL-007", destination: "doc:tarwin/decisions/tl/tl-007-lifecyclecalls-composes-the-complete-process-job-and-89062801").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
