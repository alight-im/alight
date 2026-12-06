import DocKit

/// Navigation for the `TH` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "TH decision shard", path: "tarwin/decisions/shards/th")
enum DecisionShardTH {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("TH decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 5 Tarwin implementation decision pages whose identifier prefix is TH.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "TH-001", destination: "doc:tarwin/decisions/th/th-001-thermal-enforcement-treats-actuator-acceptance-as-only-638d2158").docListItem()

        DocLink(title: "TH-002", destination: "doc:tarwin/decisions/th/th-002-the-system-channel-thermalchanged-fan-out-is-state-f0df1194").docListItem()

        DocLink(title: "TH-003", destination: "doc:tarwin/decisions/th/th-003-the-producer-wire-encoding-of-thermalchanged-is-one-082509b5").docListItem()

        DocLink(title: "TH-004", destination: "doc:tarwin/decisions/th/th-004-multi-cluster-thermal-propagation-uses-the-scheduler-s-948fa2d1").docListItem()

        DocLink(title: "TH-005", destination: "doc:tarwin/decisions/th/th-005-frequency-enforcement-evidence-is-a-refreshable-input-to-152f0acf").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
