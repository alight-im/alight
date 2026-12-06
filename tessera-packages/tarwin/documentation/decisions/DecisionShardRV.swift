import DocKit

/// Navigation for the `RV` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "RV decision shard", path: "tarwin/decisions/shards/rv")
enum DecisionShardRV {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("RV decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 5 Tarwin implementation decision pages whose identifier prefix is RV.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "RV-005", destination: "doc:tarwin/decisions/rv/rv-005-revokinghandletable-takeforkernel-is-the-revocation-4f1c5ff6").docListItem()

        DocLink(title: "RV-004", destination: "doc:tarwin/decisions/rv/rv-004-close-replacement-and-destruction-propagation-use-one-60c80f96").docListItem()

        DocLink(title: "RV-001", destination: "doc:tarwin/decisions/rv/rv-001-handle-replace-is-a-downgrade-of-the-same-fcf18bdc").docListItem()

        DocLink(title: "RV-002", destination: "doc:tarwin/decisions/rv/rv-002-moving-a-handle-through-a-channel-or-startup-fc4ce5f1").docListItem()

        DocLink(title: "RV-003", destination: "doc:tarwin/decisions/rv/rv-003-exact-handle-revocation-propagation-is-routed-through-a-8d798c16").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
