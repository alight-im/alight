import DocKit

/// Navigation for the `E2E` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "E2E decision shard", path: "tarwin/decisions/shards/e2e")
enum DecisionShardE2E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("E2E decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 4 Tarwin implementation decision pages whose identifier prefix is E2E.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "E2E-001", destination: "doc:tarwin/decisions/e2e/e2e-001-the-section-6-end-to-end-validator-treats-b38a860c").docListItem()

        DocLink(title: "E2E-002", destination: "doc:tarwin/decisions/e2e/e2e-002-an-implementation-boundary-matrix-row-is-revalidated-0d804b54").docListItem()

        DocLink(title: "E2E-006", destination: "doc:tarwin/decisions/e2e/e2e-006-the-soft-reboot-matrix-row-revalidates-its-probe-0d5323c8").docListItem()

        DocLink(title: "E2E-007", destination: "doc:tarwin/decisions/e2e/e2e-007-boot-configuration-admission-is-validated-end-to-end-6df21195").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
