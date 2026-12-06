import DocKit

/// Navigation for the `QE` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "QE decision shard", path: "tarwin/decisions/shards/qe")
enum DecisionShardQE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("QE decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 21 Tarwin implementation decision pages whose identifier prefix is QE.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "QE-001", destination: "doc:tarwin/decisions/qe/qe-001-the-end-to-end-qemu-boot-harness-conformance-0cf191a5").docListItem()

        DocLink(title: "QE-002", destination: "doc:tarwin/decisions/qe/qe-002-the-guest-image-of-the-harness-links-tarboot-0e6ab062").docListItem()

        DocLink(title: "QE-003", destination: "doc:tarwin/decisions/qe/qe-003-the-guest-reports-on-the-firmware-console-as-0f0d4b78").docListItem()

        DocLink(title: "QE-004", destination: "doc:tarwin/decisions/qe/qe-004-the-signed-kernel-entry-is-taken-from-tarboot-ce89dc44").docListItem()

        DocLink(title: "QE-005", destination: "doc:tarwin/decisions/qe/qe-005-the-harness-boots-the-composed-kernel-tessera-build-b8ae52be").docListItem()

        DocLink(title: "QE-006", destination: "doc:tarwin/decisions/qe/qe-006-after-tarboot-installs-the-kernel-the-harness-reads-b936a0d8").docListItem()

        DocLink(title: "QE-007", destination: "doc:tarwin/decisions/qe/qe-007-a-kernel-package-counts-as-not-compiling-in-94d3d6ca").docListItem()

        DocLink(title: "QE-008", destination: "doc:tarwin/decisions/qe/qe-008-the-harness-boots-tarboot-s-uefi-application-a-207e0dad").docListItem()

        DocLink(title: "QE-009", destination: "doc:tarwin/decisions/qe/qe-009-a-build-step-that-a-signal-ended-or-14b92765").docListItem()

        DocLink(title: "QE-010", destination: "doc:tarwin/decisions/qe/qe-010-the-composed-kernel-s-stages-before-processors-are-93daf268").docListItem()

        DocLink(title: "QE-011", destination: "doc:tarwin/decisions/qe/qe-011-for-tarboot-s-uefi-application-a-stage-word-a156ab4f").docListItem()

        DocLink(title: "QE-012", destination: "doc:tarwin/decisions/qe/qe-012-the-end-to-end-harness-does-not-compile-5026f1b7").docListItem()

        DocLink(title: "QE-013", destination: "doc:tarwin/decisions/qe/qe-013-run-sh-first-snapshots-the-tarwin-packages-the-b8370ac4").docListItem()

        DocLink(title: "QE-014", destination: "doc:tarwin/decisions/qe/qe-014-on-x64-run-sh-boots-the-staged-kernel-a8f9df4b").docListItem()

        DocLink(title: "QE-016", destination: "doc:tarwin/decisions/qe/qe-016-when-run-sh-itself-chose-kvm-for-x64-521ac9c0").docListItem()

        DocLink(title: "QE-017", destination: "doc:tarwin/decisions/qe/qe-017-for-x64-secure-uefi-the-harness-extends-only-a6987517").docListItem()

        DocLink(title: "QE-018", destination: "doc:tarwin/decisions/qe/qe-018-x64-tarboot-uefi-boots-qemu-s-stock-x64-e0c943e8").docListItem()

        DocLink(title: "QE-019", destination: "doc:tarwin/decisions/qe/qe-019-the-section-6-3-wrong-slot-machine-scenario-75764496").docListItem()

        DocLink(title: "QE-020", destination: "doc:tarwin/decisions/qe/qe-020-the-x64-section-6-5-uefi-slot-scenarios-1fcaf7f0").docListItem()

        DocLink(title: "QE-021", destination: "doc:tarwin/decisions/qe/qe-021-the-section-6-6-handoff-scenarios-are-a-78aed094").docListItem()

        DocLink(title: "QE-022", destination: "doc:tarwin/decisions/qe/qe-022-soft-reboot-validation-is-a-separate-end-to-8010d1d6").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
