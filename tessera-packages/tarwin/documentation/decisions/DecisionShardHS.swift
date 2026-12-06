import DocKit

/// Navigation for the `HS` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "HS decision shard", path: "tarwin/decisions/shards/hs")
enum DecisionShardHS {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("HS decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 17 Tarwin implementation decision pages whose identifier prefix is HS.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "HS-001", destination: "doc:tarwin/decisions/hs/hs-001-the-kernel-stays-the-kernel-objects-handles-rights-d96ebbc0").docListItem()

        DocLink(title: "HS-002", destination: "doc:tarwin/decisions/hs/hs-002-one-tessera-process-is-one-macos-process-the-dd7f6de6").docListItem()

        DocLink(title: "HS-003", destination: "doc:tarwin/decisions/hs/hs-003-libtessera-apps-run-as-their-signed-tarwin-elf-0c2df832").docListItem()

        DocLink(title: "HS-004", destination: "doc:tarwin/decisions/hs/hs-004-the-gate-is-a-combined-mach-msg-send-90a91a44").docListItem()

        DocLink(title: "HS-005", destination: "doc:tarwin/decisions/hs/hs-005-svc-0-sites-are-rewritten-at-load-the-ebad0a80").docListItem()

        DocLink(title: "HS-006", destination: "doc:tarwin/decisions/hs/hs-006-port-rings-tarwin-md-section-10-5-the-06f7638e").docListItem()

        DocLink(title: "HS-007", destination: "doc:tarwin/decisions/hs/hs-007-tarwind-never-asks-for-another-task-s-task-9dae3b1d").docListItem()

        DocLink(title: "HS-008", destination: "doc:tarwin/decisions/hs/hs-008-every-task-runs-under-a-generated-sandbox-init-7b31129d").docListItem()

        DocLink(title: "HS-009", destination: "doc:tarwin/decisions/hs/hs-009-images-execute-from-map-jit-memory-written-once-39513988").docListItem()

        DocLink(title: "HS-010", destination: "doc:tarwin/decisions/hs/hs-010-threads-are-host-threads-tarwin-sched-keeps-the-cdeb86d6").docListItem()

        DocLink(title: "HS-011", destination: "doc:tarwin/decisions/hs/hs-011-storage-is-trfs-in-tarwind-over-a-file-d43c4258").docListItem()

        DocLink(title: "HS-012", destination: "doc:tarwin/decisions/hs/hs-012-networking-tarwin-endpoints-are-backed-by-bsd-sockets-e1dea77e").docListItem()

        DocLink(title: "HS-013", destination: "doc:tarwin/decisions/hs/hs-013-the-hosted-rendering-backend-is-metal-beneath-ember-e3b1bd1f").docListItem()

        DocLink(title: "HS-014", destination: "doc:tarwin/decisions/hs/hs-014-input-audio-power-and-sensors-are-hosted-devicekit-daf8525a").docListItem()

        DocLink(title: "HS-015", destination: "doc:tarwin/decisions/hs/hs-015-swift-profiles-follow-tarwin-md-section-8-1-771fd870").docListItem()

        DocLink(title: "HS-016", destination: "doc:tarwin/decisions/hs/hs-016-apple-silicon-only-x64-macs-are-not-offered-1d2af787").docListItem()

        DocLink(title: "HS-017", destination: "doc:tarwin/decisions/hs/hs-017-hosted-runs-are-extra-evidence-never-a-substitute-a6f69e6d").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
