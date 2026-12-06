import DocKit

/// Navigation for the `SE` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "SE decision shard", path: "tarwin/decisions/shards/se")
enum DecisionShardSE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("SE decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 87 Tarwin implementation decision pages whose identifier prefix is SE.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "SE-103", destination: "doc:tarwin/decisions/se/se-103-the-loader-keeps-an-image-s-blake3-chaining-27839278").docListItem()

        DocLink(title: "SE-102", destination: "doc:tarwin/decisions/se/se-102-the-build-identifier-s-blake3-tree-verification-lives-2291ab3b").docListItem()

        DocLink(title: "SE-101", destination: "doc:tarwin/decisions/se/se-101-canonical-revocation-members-are-produced-only-through-the-b3b5ce46").docListItem()

        DocLink(title: "SE-100", destination: "doc:tarwin/decisions/se/se-100-dice-attestation-issuance-is-a-write-nothing-boundary-79bcda5c").docListItem()

        DocLink(title: "SE-099", destination: "doc:tarwin/decisions/se/se-099-attestation-statement-issuance-proves-transcript-and-quote-d88d2571").docListItem()

        DocLink(title: "SE-098", destination: "doc:tarwin/decisions/se/se-098-every-caller-supplied-byte-interval-of-a-kernel-e47ef41c").docListItem()

        DocLink(title: "SE-095", destination: "doc:tarwin/decisions/se/se-095-platform-key-enrollment-proof-transcript-construction-is-a-da49f026").docListItem()

        DocLink(title: "SE-094", destination: "doc:tarwin/decisions/se/se-094-dice-attestation-issuance-admits-only-input-byte-intervals-f93d21c5").docListItem()

        DocLink(title: "SE-092", destination: "doc:tarwin/decisions/se/se-092-aarch64-user-process-key-material-becomes-process-state-afdd5c36").docListItem()

        DocLink(title: "SE-093", destination: "doc:tarwin/decisions/se/se-093-protection-key-activation-is-admitted-machine-wide-by-33f250a0").docListItem()

        DocLink(title: "SE-091", destination: "doc:tarwin/decisions/se/se-091-x64-supervisor-shadow-stack-activation-has-a-canonical-8617dd8d").docListItem()

        DocLink(title: "SE-090", destination: "doc:tarwin/decisions/se/se-090-the-architecture-hardware-entropy-sources-are-canonical-3e5016cc").docListItem()

        DocLink(title: "SE-087", destination: "doc:tarwin/decisions/se/se-087-kernel-randomness-consumes-the-boot-composition-s-exact-9c68358c").docListItem()

        DocLink(title: "SE-086", destination: "doc:tarwin/decisions/se/se-086-the-booted-machine-s-kernel-security-state-is-29998821").docListItem()

        DocLink(title: "SE-085", destination: "doc:tarwin/decisions/se/se-085-kernel-runtime-measurements-on-a-dice-machine-are-eebcc8b7").docListItem()

        DocLink(title: "SE-084", destination: "doc:tarwin/decisions/se/se-084-on-the-hosted-machine-the-random-service-owns-c0bc8005").docListItem()

        DocLink(title: "SE-083", destination: "doc:tarwin/decisions/se/se-083-the-machine-generation-shared-page-is-the-canonical-8cc67b1f").docListItem()

        DocLink(title: "SE-082", destination: "doc:tarwin/decisions/se/se-082-a-user-s-enrolled-platform-key-lives-at-f4b92461").docListItem()

        DocLink(title: "SE-081", destination: "doc:tarwin/decisions/se/se-081-the-x64-supervisor-protection-key-is-installed-per-526bac71").docListItem()

        DocLink(title: "SE-080", destination: "doc:tarwin/decisions/se/se-080-the-aarch64-permission-overlay-is-installed-per-cpu-efce47e1").docListItem()

        DocLink(title: "SE-079", destination: "doc:tarwin/decisions/se/se-079-aes-key-wrap-and-unwrap-and-hkdf-sha-2e1a2b2b").docListItem()

        DocLink(title: "SE-078", destination: "doc:tarwin/decisions/se/se-078-non-keyed-hosted-protected-data-has-the-same-aebf8694").docListItem()

        DocLink(title: "SE-077", destination: "doc:tarwin/decisions/se/se-077-chachastream-output-is-the-continuous-concatenation-of-the-dc41e519").docListItem()

        DocLink(title: "SE-076", destination: "doc:tarwin/decisions/se/se-076-se-074-s-separate-hmac-drbg-entropy-pool-43066dcc").docListItem()

        DocLink(title: "SE-075", destination: "doc:tarwin/decisions/se/se-075-sealed-storage-seal-and-open-operations-admit-only-c9deac5c").docListItem()

        DocLink(title: "SE-073", destination: "doc:tarwin/decisions/se/se-073-a-per-user-key-lives-at-rest-only-1c3a52e8").docListItem()

        DocLink(title: "SE-074", destination: "doc:tarwin/decisions/se/se-074-the-machine-s-randomness-is-one-entropy-pool-14f6ce0a").docListItem()

        DocLink(title: "SE-066", destination: "doc:tarwin/decisions/se/se-066-boot-resource-recording-has-a-detailed-result-in-4732a413").docListItem()

        DocLink(title: "SE-067", destination: "doc:tarwin/decisions/se/se-067-the-first-conformance-guest-security-case-is-the-60441e83").docListItem()

        DocLink(title: "SE-065", destination: "doc:tarwin/decisions/se/se-065-protected-translation-tables-occupy-a-caller-chosen-region-5224cd7d").docListItem()

        DocLink(title: "SE-064", destination: "doc:tarwin/decisions/se/se-064-the-kernel-loader-s-aarch64-storagepointersigner-is-48238ce6").docListItem()

        DocLink(title: "SE-001", destination: "doc:tarwin/decisions/se/se-001-represent-every-kernel-key-by-an-opaque-non-75aabbef").docListItem()

        DocLink(title: "SE-002", destination: "doc:tarwin/decisions/se/se-002-verify-the-blake3-tree-proof-for-the-exact-6f02456c").docListItem()

        DocLink(title: "SE-003", destination: "doc:tarwin/decisions/se/se-003-missing-cpu-data-or-an-incomplete-speculative-mitigation-40473afc").docListItem()

        DocLink(title: "SE-004", destination: "doc:tarwin/decisions/se/se-004-attestation-verification-binds-the-verifier-nonce-the-d44609c3").docListItem()

        DocLink(title: "SE-005", destination: "doc:tarwin/decisions/se/se-005-keep-each-train-s-revocation-list-as-sorted-d418f1b8").docListItem()

        DocLink(title: "SE-006", destination: "doc:tarwin/decisions/se/se-006-evaluate-hardening-as-architecture-independent-enforced-a8ed8667").docListItem()

        DocLink(title: "SE-007", destination: "doc:tarwin/decisions/se/se-007-admit-a-device-to-a-driver-only-with-1178961f").docListItem()

        DocLink(title: "SE-008", destination: "doc:tarwin/decisions/se/se-008-treat-heap-type-isolation-allocation-zero-initialization-f04938af").docListItem()

        DocLink(title: "SE-009", destination: "doc:tarwin/decisions/se/se-009-admit-sealed-dynamic-cpu-code-only-when-the-c1210838").docListItem()

        DocLink(title: "SE-010", destination: "doc:tarwin/decisions/se/se-010-certificate-revocation-applies-to-every-certificate-in-441e1262").docListItem()

        DocLink(title: "SE-011", destination: "doc:tarwin/decisions/se/se-011-treat-kernel-address-randomization-as-a-required-hardening-7c46543a").docListItem()

        DocLink(title: "SE-012", destination: "doc:tarwin/decisions/se/se-012-keep-the-attestation-verifier-s-known-boot-states-af758ec8").docListItem()

        DocLink(title: "SE-013", destination: "doc:tarwin/decisions/se/se-013-canonical-entitlement-arrays-are-indexed-once-after-rfc-5e6fe106").docListItem()

        DocLink(title: "SE-014", destination: "doc:tarwin/decisions/se/se-014-user-executable-mapping-admission-is-the-conjunction-of-57c2a7b8").docListItem()

        DocLink(title: "SE-015", destination: "doc:tarwin/decisions/se/se-015-ed25519-verification-is-strict-rfc-8032-with-canonical-779117e2").docListItem()

        DocLink(title: "SE-016", destination: "doc:tarwin/decisions/se/se-016-seal-boot-measurement-keys-to-the-complete-five-372be6eb").docListItem()

        DocLink(title: "SE-017", destination: "doc:tarwin/decisions/se/se-017-retiring-a-kernel-key-always-retires-the-kernel-baee6ca7").docListItem()

        DocLink(title: "SE-018", destination: "doc:tarwin/decisions/se/se-018-a-process-initiated-protection-change-is-never-an-c78ebfc9").docListItem()

        DocLink(title: "SE-019", destination: "doc:tarwin/decisions/se/se-019-sandbox-admission-is-a-fixed-cost-capability-boundary-7f7bd98d").docListItem()

        DocLink(title: "SE-033", destination: "doc:tarwin/decisions/se/se-033-kernel-security-and-the-security-service-are-separate-46e04598").docListItem()

        DocLink(title: "SE-034", destination: "doc:tarwin/decisions/se/se-034-developer-certificate-artifact-admission-covers-every-a2b992b7").docListItem()

        DocLink(title: "SE-035", destination: "doc:tarwin/decisions/se/se-035-kernel-entitlement-operation-admission-exposes-separate-55b862c2").docListItem()

        DocLink(title: "SE-036", destination: "doc:tarwin/decisions/se/se-036-kernel-key-objects-are-non-copyable-swift-values-0f4b4ae5").docListItem()

        DocLink(title: "SE-037", destination: "doc:tarwin/decisions/se/se-037-the-user-copy-gate-masks-interrupts-inside-the-a3c0d251").docListItem()

        DocLink(title: "SE-038", destination: "doc:tarwin/decisions/se/se-038-kernel-random-secret-material-is-erased-at-ownership-cb4ac16d").docListItem()

        DocLink(title: "SE-039", destination: "doc:tarwin/decisions/se/se-039-attestation-nonces-are-admissible-only-from-16-through-678cdb24").docListItem()

        DocLink(title: "SE-040", destination: "doc:tarwin/decisions/se/se-040-the-gated-writer-validates-a-page-table-store-5404a2c8").docListItem()

        DocLink(title: "SE-041", destination: "doc:tarwin/decisions/se/se-041-kernel-held-ed25519-keys-sign-with-arithmetic-separate-7ee57181").docListItem()

        DocLink(title: "SE-042", destination: "doc:tarwin/decisions/se/se-042-dice-attestation-evidence-is-a-fixed-binary-chain-8f5e4ffe").docListItem()

        DocLink(title: "SE-043", destination: "doc:tarwin/decisions/se/se-043-the-compile-service-role-sections-7-4-and-e0efc06d").docListItem()

        DocLink(title: "SE-044", destination: "doc:tarwin/decisions/se/se-044-the-kernel-stack-protector-section-25-2-uses-48d19d03").docListItem()

        DocLink(title: "SE-045", destination: "doc:tarwin/decisions/se/se-045-the-keys-the-kernel-holds-itself-live-in-07bca4bb").docListItem()

        DocLink(title: "SE-046", destination: "doc:tarwin/decisions/se/se-046-keyring-derivation-is-hkdf-sha-256-rfc-5869-08f13b45").docListItem()

        DocLink(title: "SE-047", destination: "doc:tarwin/decisions/se/se-047-the-kernel-signs-with-ml-dsa-65-fips-e09e2945").docListItem()

        DocLink(title: "SE-048", destination: "doc:tarwin/decisions/se/se-048-a-device-signature-is-3373-bytes-the-ed25519-97a16a4a").docListItem()

        DocLink(title: "SE-049", destination: "doc:tarwin/decisions/se/se-049-protected-data-other-than-page-tables-has-a-f6c56c6e").docListItem()

        DocLink(title: "SE-050", destination: "doc:tarwin/decisions/se/se-050-the-security-half-of-the-section-25-8-305ad2eb").docListItem()

        DocLink(title: "SE-051", destination: "doc:tarwin/decisions/se/se-051-bootspeculationadmission-admits-a-machine-for-section-25-8-a98815a2").docListItem()

        DocLink(title: "SE-052", destination: "doc:tarwin/decisions/se/se-052-the-index-mask-of-section-25-8-is-0442ae0a").docListItem()

        DocLink(title: "SE-053", destination: "doc:tarwin/decisions/se/se-053-the-speculative-execution-suite-of-section-34-1-3f7a7e4e").docListItem()

        DocLink(title: "SE-054", destination: "doc:tarwin/decisions/se/se-054-the-kernel-reads-a-signed-entitlement-note-through-10296ac0").docListItem()

        DocLink(title: "SE-055", destination: "doc:tarwin/decisions/se/se-055-tessera-driver-is-read-only-from-an-image-fc8cb6f2").docListItem()

        DocLink(title: "SE-056", destination: "doc:tarwin/decisions/se/se-056-code-signing-state-and-entitlement-records-section-25-1c0dad15").docListItem()

        DocLink(title: "SE-057", destination: "doc:tarwin/decisions/se/se-057-the-rights-of-resources-section-25-2-handle-ea61386f").docListItem()

        DocLink(title: "SE-058", destination: "doc:tarwin/decisions/se/se-058-on-the-hosted-machine-the-kernel-s-protected-c820a846").docListItem()

        DocLink(title: "SE-059", destination: "doc:tarwin/decisions/se/se-059-the-kernel-s-protected-data-is-kernelprotecteddata-port-ce08a4af").docListItem()

        DocLink(title: "SE-060", destination: "doc:tarwin/decisions/se/se-060-protectedmemoryport-has-two-implementations-for-real-3deaffc4").docListItem()

        DocLink(title: "SE-061", destination: "doc:tarwin/decisions/se/se-061-tessera-power-wake-and-tessera-power-wakelock-tw-1eafc890").docListItem()

        DocLink(title: "SE-062", destination: "doc:tarwin/decisions/se/se-062-the-speculation-execution-probe-tarwin-security-tests-b23ee982").docListItem()

        DocLink(title: "SE-068", destination: "doc:tarwin/decisions/se/se-068-kernelprotecteddata-clearprotectedpagetablepage-zeros-one-91c1f0bb").docListItem()

        DocLink(title: "SE-070", destination: "doc:tarwin/decisions/se/se-070-on-a-machine-with-protection-keys-protected-data-0ec8d89c").docListItem()

        DocLink(title: "SE-069", destination: "doc:tarwin/decisions/se/se-069-tarwin-security-attest-is-the-layer-3-measured-bed3bef3").docListItem()

        DocLink(title: "SE-071", destination: "doc:tarwin/decisions/se/se-071-live-pcr-validation-uses-one-tpm2-pcr-read-5a4a502e").docListItem()

        DocLink(title: "SE-072", destination: "doc:tarwin/decisions/se/se-072-sealed-storage-is-the-keyring-s-sealing-key-ee55a05e").docListItem()

        DocLink(title: "SE-088", destination: "doc:tarwin/decisions/se/se-088-exact-once-boot-entropy-consumption-has-one-reusable-f5673760").docListItem()

        DocLink(title: "SE-089", destination: "doc:tarwin/decisions/se/se-089-hardware-entropy-collection-is-canonical-in-b828c36c").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
