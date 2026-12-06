import DocKit

/// Navigation for the `PR` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "PR decision shard", path: "tarwin/decisions/shards/pr")
enum DecisionShardPR {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("PR decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 62 Tarwin implementation decision pages whose identifier prefix is PR.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "PR-062", destination: "doc:tarwin/decisions/pr/pr-062-probe-text-carries-the-target-s-backward-edge-20c7cc4a").docListItem()

        DocLink(title: "PR-001", destination: "doc:tarwin/decisions/pr/pr-001-analyze-a-structured-postorder-control-flow-graph-charging-9dc4d293").docListItem()

        DocLink(title: "PR-002", destination: "doc:tarwin/decisions/pr/pr-002-a-probe-declares-at-most-64-maps-attachment-db0e5d2d").docListItem()

        DocLink(title: "PR-003", destination: "doc:tarwin/decisions/pr/pr-003-direct-probe-loads-and-stores-are-accepted-only-cab5d49a").docListItem()

        DocLink(title: "PR-004", destination: "doc:tarwin/decisions/pr/pr-004-probe-ring-records-are-fixed-at-at-most-d9318a50").docListItem()

        DocLink(title: "PR-005", destination: "doc:tarwin/decisions/pr/pr-005-hook-dispatch-brackets-native-probe-entry-with-the-c807b944").docListItem()

        DocLink(title: "PR-006", destination: "doc:tarwin/decisions/pr/pr-006-probe-metadata-lives-in-a-canonical-tarwin-probe-317caeff").docListItem()

        DocLink(title: "PR-007", destination: "doc:tarwin/decisions/pr/pr-007-a-probe-hash-table-map-is-a-fixed-1fff156e").docListItem()

        DocLink(title: "PR-008", destination: "doc:tarwin/decisions/pr/pr-008-probe-attachment-state-is-noncopyable-and-hook-dispatch-a7bc93c4").docListItem()

        DocLink(title: "PR-009", destination: "doc:tarwin/decisions/pr/pr-009-verifier-control-flow-represents-hash-table-and-ring-ce4feb0a").docListItem()

        DocLink(title: "PR-010", destination: "doc:tarwin/decisions/pr/pr-010-the-authenticated-manifest-carries-the-exact-nonzero-64-a905d925").docListItem()

        DocLink(title: "PR-011", destination: "doc:tarwin/decisions/pr/pr-011-scalar-hook-contexts-are-fixed-train-private-arrays-ac8e2fc1").docListItem()

        DocLink(title: "PR-012", destination: "doc:tarwin/decisions/pr/pr-012-a-redirect-verdict-is-accepted-only-after-the-7fdf39c1").docListItem()

        DocLink(title: "PR-013", destination: "doc:tarwin/decisions/pr/pr-013-array-per-cpu-array-and-hash-table-probe-ef09ac71").docListItem()

        DocLink(title: "PR-014", destination: "doc:tarwin/decisions/pr/pr-014-probe-map-operations-that-can-mutate-backing-state-c7e3ee7d").docListItem()

        DocLink(title: "PR-015", destination: "doc:tarwin/decisions/pr/pr-015-probe-map-object-creation-uses-one-canonical-d355bf8c").docListItem()

        DocLink(title: "PR-016", destination: "doc:tarwin/decisions/pr/pr-016-the-compile-service-emits-one-canonical-elf64-et-e2d9517b").docListItem()

        DocLink(title: "PR-017", destination: "doc:tarwin/decisions/pr/pr-017-a-probe-ring-has-one-noncopyable-service-user-90f4dbe9").docListItem()

        DocLink(title: "PR-018", destination: "doc:tarwin/decisions/pr/pr-018-device-key-probe-authentication-uses-a-detached-fixed-277ef0e6").docListItem()

        DocLink(title: "PR-019", destination: "doc:tarwin/decisions/pr/pr-019-compiler-verification-evidence-is-exchanged-as-a-canonical-67b37097").docListItem()

        DocLink(title: "PR-020", destination: "doc:tarwin/decisions/pr/pr-020-the-manifest-hardening-word-uses-tarwin-security-s-9675666e").docListItem()

        DocLink(title: "PR-021", destination: "doc:tarwin/decisions/pr/pr-021-every-outcome-bit-currently-defined-by-tarwin-security-b5504b21").docListItem()

        DocLink(title: "PR-022", destination: "doc:tarwin/decisions/pr/pr-022-the-public-native-probe-attachment-boundary-takes-the-8a9b59df").docListItem()

        DocLink(title: "PR-023", destination: "doc:tarwin/decisions/pr/pr-023-hybrid-probe-signature-verification-proves-byte-range-2d0e0405").docListItem()

        DocLink(title: "PR-024", destination: "doc:tarwin/decisions/pr/pr-024-verification-artifacts-used-by-the-compile-sign-pipeline-8467a15b").docListItem()

        DocLink(title: "PR-025", destination: "doc:tarwin/decisions/pr/pr-025-tpvf-version-2-header-byte-5-carries-exactly-8489bfee").docListItem()

        DocLink(title: "PR-026", destination: "doc:tarwin/decisions/pr/pr-026-the-native-code-entry-named-by-the-compile-bc6c4bed").docListItem()

        DocLink(title: "PR-027", destination: "doc:tarwin/decisions/pr/pr-027-the-kernel-image-parser-revalidates-the-same-forward-5492c590").docListItem()

        DocLink(title: "PR-028", destination: "doc:tarwin/decisions/pr/pr-028-a-probe-attachment-is-bound-at-the-public-bc46c6c8").docListItem()

        DocLink(title: "PR-029", destination: "doc:tarwin/decisions/pr/pr-029-a-kernel-hook-site-is-a-probehookpoint-one-31de22f1").docListItem()

        DocLink(title: "PR-030", destination: "doc:tarwin/decisions/pr/pr-030-attaching-through-a-hook-point-is-two-steps-147facd4").docListItem()

        DocLink(title: "PR-031", destination: "doc:tarwin/decisions/pr/pr-031-hook-identifiers-are-dense-a-probehookdirectory-over-e743ced2").docListItem()

        DocLink(title: "PR-032", destination: "doc:tarwin/decisions/pr/pr-032-a-native-probe-entry-returns-its-verdict-in-848adb3d").docListItem()

        DocLink(title: "PR-033", destination: "doc:tarwin/decisions/pr/pr-033-each-hook-family-has-one-typed-context-constructor-5b9bcfbc").docListItem()

        DocLink(title: "PR-034", destination: "doc:tarwin/decisions/pr/pr-034-at-a-filter-site-an-unarmed-point-passes-6abc1acf").docListItem()

        DocLink(title: "PR-035", destination: "doc:tarwin/decisions/pr/pr-035-a-probe-is-one-embedded-swift-module-the-d9f2795d").docListItem()

        DocLink(title: "PR-036", destination: "doc:tarwin/decisions/pr/pr-036-the-verifier-front-end-probefrontend-judges-the-module-7be3f805").docListItem()

        DocLink(title: "PR-037", destination: "doc:tarwin/decisions/pr/pr-037-each-instruction-of-the-module-is-charged-a-9cec88d3").docListItem()

        DocLink(title: "PR-038", destination: "doc:tarwin/decisions/pr/pr-038-swift-s-own-run-time-checks-stay-in-ca5af7c0").docListItem()

        DocLink(title: "PR-039", destination: "doc:tarwin/decisions/pr/pr-039-a-probe-image-reaches-the-kernel-helpers-through-e9c1cd82").docListItem()

        DocLink(title: "PR-040", destination: "doc:tarwin/decisions/pr/pr-040-the-compile-service-links-the-swift-compiler-s-b9806f23").docListItem()

        DocLink(title: "PR-041", destination: "doc:tarwin/decisions/pr/pr-041-helpers-act-on-the-helper-frame-of-the-7d873202").docListItem()

        DocLink(title: "PR-042", destination: "doc:tarwin/decisions/pr/pr-042-the-dispatcher-reports-the-native-word-0xff-for-d166f728").docListItem()

        DocLink(title: "PR-043", destination: "doc:tarwin/decisions/pr/pr-043-a-filter-hit-s-packet-reaches-the-packet-9253c118").docListItem()

        DocLink(title: "PR-044", destination: "doc:tarwin/decisions/pr/pr-044-probe-machine-code-obeys-a-probe-code-model-a72df6f9").docListItem()

        DocLink(title: "PR-045", destination: "doc:tarwin/decisions/pr/pr-045-the-dispatcher-enters-an-image-through-tarwin-probe-6dfec52f").docListItem()

        DocLink(title: "PR-046", destination: "doc:tarwin/decisions/pr/pr-046-one-dispatcher-stands-between-the-hook-points-and-f0316733").docListItem()

        DocLink(title: "PR-047", destination: "doc:tarwin/decisions/pr/pr-047-the-conformance-guest-s-native-probes-cases-use-d0353e54").docListItem()

        DocLink(title: "PR-048", destination: "doc:tarwin/decisions/pr/pr-048-probe-attach-over-the-native-call-context-probe-d713a182").docListItem()

        DocLink(title: "PR-049", destination: "doc:tarwin/decisions/pr/pr-049-a-map-handle-passed-to-probe-attach-is-e6a26b48").docListItem()

        DocLink(title: "PR-050", destination: "doc:tarwin/decisions/pr/pr-050-a-probe-stays-attached-until-its-probe-object-39f526d4").docListItem()

        DocLink(title: "PR-051", destination: "doc:tarwin/decisions/pr/pr-051-buildandsignprobe-is-the-compile-service-s-source-to-0f0288b0").docListItem()

        DocLink(title: "PR-052", destination: "doc:tarwin/decisions/pr/pr-052-buildandsignprobewithkeyring-is-the-keyring-backed-form-of-2c8c5cb8").docListItem()

        DocLink(title: "PR-053", destination: "doc:tarwin/decisions/pr/pr-053-section-27-3-s-effect-column-limits-mutation-16263a0a").docListItem()

        DocLink(title: "PR-054", destination: "doc:tarwin/decisions/pr/pr-054-tarwinobserveentries-is-a-separate-adaptation-target-that-9e4d97e7").docListItem()

        DocLink(title: "PR-055", destination: "doc:tarwin/decisions/pr/pr-055-tarwin-probe-build-signs-when-given-signed-output-4fc86ef6").docListItem()

        DocLink(title: "PR-056", destination: "doc:tarwin/decisions/pr/pr-056-a-probe-is-compiled-with-the-target-s-c8fe1e7b").docListItem()

        DocLink(title: "PR-058", destination: "doc:tarwin/decisions/pr/pr-058-verified-probe-admission-is-one-composition-operation-4f29db9c").docListItem()

        DocLink(title: "PR-059", destination: "doc:tarwin/decisions/pr/pr-059-probe-verification-trust-is-composed-directly-over-4f56d00c").docListItem()

        DocLink(title: "PR-060", destination: "doc:tarwin/decisions/pr/pr-060-live-probe-revocation-trust-uses-a-two-slot-b1661641").docListItem()

        DocLink(title: "PR-057", destination: "doc:tarwin/decisions/pr/pr-057-the-shared-ring-memory-layout-of-pr-049-6b1cbbfa").docListItem()

        DocLink(title: "PR-061", destination: "doc:tarwin/decisions/pr/pr-061-sealing-verified-probe-text-performs-the-architecture-s-a626007c").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
