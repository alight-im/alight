import DocKit

/// Navigation for the `JT` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "JT decision shard", path: "tarwin/decisions/shards/jt")
enum DecisionShardJT {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("JT decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 7 Tarwin implementation decision pages whose identifier prefix is JT.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "JT-011", destination: "doc:tarwin/decisions/jt/jt-011-realtime-cap-tightening-is-monotonic-in-the-job-e178d0c3").docListItem()

        DocLink(title: "JT-009", destination: "doc:tarwin/decisions/jt/jt-009-process-membership-carries-an-immutable-fixed-footprint-101f3710").docListItem()

        DocLink(title: "JT-008", destination: "doc:tarwin/decisions/jt/jt-008-the-owner-parent-kernel-memory-charge-of-a-fc67dd9b").docListItem()

        DocLink(title: "JT-007", destination: "doc:tarwin/decisions/jt/jt-007-occupied-job-tree-registry-slots-themselves-consume-the-15c80ae3").docListItem()

        DocLink(title: "JT-006", destination: "doc:tarwin/decisions/jt/jt-006-kernel-memory-allocated-on-a-job-s-behalf-34427e94").docListItem()

        DocLink(title: "JT-005", destination: "doc:tarwin/decisions/jt/jt-005-the-exactly-once-dead-publication-of-jt-002-dc12119d").docListItem()

        DocLink(title: "JT-010", destination: "doc:tarwin/decisions/jt/jt-010-job-policy-carries-the-realtime-reservation-cap-as-bfe113e0").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
