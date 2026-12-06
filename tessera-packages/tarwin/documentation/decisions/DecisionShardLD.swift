import DocKit

/// Navigation for the `LD` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "LD decision shard", path: "tarwin/decisions/shards/ld")
enum DecisionShardLD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("LD decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 156 Tarwin implementation decision pages whose identifier prefix is LD.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "LD-159", destination: "doc:tarwin/decisions/ld/ld-159-batch-closure-symbol-resolution-is-resolvelinkclosure-in-24592c46").docListItem()

        DocLink(title: "LD-158", destination: "doc:tarwin/decisions/ld/ld-158-tvisa-18-2-section-order-is-enforced-as-5da97935").docListItem()

        DocLink(title: "LD-157", destination: "doc:tarwin/decisions/ld/ld-157-a-compile-service-code-object-s-measurement-cache-8683f96a").docListItem()

        DocLink(title: "LD-001", destination: "doc:tarwin/decisions/ld/ld-001-treat-pt-tls-as-one-singular-nonempty-template-1d278564").docListItem()

        DocLink(title: "LD-002", destination: "doc:tarwin/decisions/ld/ld-002-reject-unknown-note-types-in-the-tessera-owner-3dcd7d51").docListItem()

        DocLink(title: "LD-003", destination: "doc:tarwin/decisions/ld/ld-003-treat-tirfeat-as-exactly-the-bytes-controlled-by-ba30f777").docListItem()

        DocLink(title: "LD-004", destination: "doc:tarwin/decisions/ld/ld-004-treat-authorized-relative-authenticated-and-tls-relocation-14164d15").docListItem()

        DocLink(title: "LD-005", destination: "doc:tarwin/decisions/ld/ld-005-use-standard-relr-bitmap-tagging-in-the-relative-eecd8715").docListItem()

        DocLink(title: "LD-006", destination: "doc:tarwin/decisions/ld/ld-006-treat-section-7-5-as-permitting-no-loader-2540d8ab").docListItem()

        DocLink(title: "LD-007", destination: "doc:tarwin/decisions/ld/ld-007-represent-trusted-cpu-features-to-the-dispatch-loader-f3c0f181").docListItem()

        DocLink(title: "LD-008", destination: "doc:tarwin/decisions/ld/ld-008-apply-tls-records-using-a-separately-established-signed-5c510546").docListItem()

        DocLink(title: "LD-009", destination: "doc:tarwin/decisions/ld/ld-009-apply-imports-from-a-caller-supplied-stable-array-91a79333").docListItem()

        DocLink(title: "LD-010", destination: "doc:tarwin/decisions/ld/ld-010-apply-runtime-slots-from-a-stable-caller-authorized-8b457b8c").docListItem()

        DocLink(title: "LD-011", destination: "doc:tarwin/decisions/ld/ld-011-fill-feature-bytes-by-querying-a-trusted-cpu-fee21549").docListItem()

        DocLink(title: "LD-012", destination: "doc:tarwin/decisions/ld/ld-012-represent-process-scalable-vector-state-to-image-admission-10e580b7").docListItem()

        DocLink(title: "LD-013", destination: "doc:tarwin/decisions/ld/ld-013-classify-image-sharing-pages-from-pt-load-write-a1cdb5d4").docListItem()

        DocLink(title: "LD-014", destination: "doc:tarwin/decisions/ld/ld-014-compose-x64-rv64-and-aarch64-protection-planning-trap-d7cc4209").docListItem()

        DocLink(title: "LD-015", destination: "doc:tarwin/decisions/ld/ld-015-carry-native-initializers-in-the-optional-non-loaded-80754900").docListItem()

        DocLink(title: "LD-016", destination: "doc:tarwin/decisions/ld/ld-016-validate-tirtrap-exactly-under-tvisa-section-17-10-3a0f4d76").docListItem()

        DocLink(title: "LD-017", destination: "doc:tarwin/decisions/ld/ld-017-plan-pt-gnu-relro-sealing-only-for-pages-e2983b4c").docListItem()

        DocLink(title: "LD-018", destination: "doc:tarwin/decisions/ld/ld-018-represent-final-page-protections-as-independent-present-4525bf1d").docListItem()

        DocLink(title: "LD-019", destination: "doc:tarwin/decisions/ld/ld-019-keep-native-code-page-invalidation-state-separate-from-2c21064f").docListItem()

        DocLink(title: "LD-020", destination: "doc:tarwin/decisions/ld/ld-020-validate-the-target-note-s-complete-feature-closure-1d648d6e").docListItem()

        DocLink(title: "LD-021", destination: "doc:tarwin/decisions/ld/ld-021-validate-note-4-admission-inside-signing-candidate-1ef98529").docListItem()

        DocLink(title: "LD-022", destination: "doc:tarwin/decisions/ld/ld-022-validate-note-3-grants-as-a-subset-of-b60eb152").docListItem()

        DocLink(title: "LD-023", destination: "doc:tarwin/decisions/ld/ld-023-validate-the-tsg1-chain-member-as-the-exact-6aa5f511").docListItem()

        DocLink(title: "LD-024", destination: "doc:tarwin/decisions/ld/ld-024-parse-x-509-certificates-with-strict-allocation-free-ab2d3165").docListItem()

        DocLink(title: "LD-027", destination: "doc:tarwin/decisions/ld/ld-027-validate-certificate-signatures-as-a-separate-chain-23c93935").docListItem()

        DocLink(title: "LD-028", destination: "doc:tarwin/decisions/ld/ld-028-bind-qemu-tsg1-authentication-to-validated-certificate-b13418d1").docListItem()

        DocLink(title: "LD-029", destination: "doc:tarwin/decisions/ld/ld-029-enforce-certificate-time-validity-during-tir-chain-1521e557").docListItem()

        DocLink(title: "LD-030", destination: "doc:tarwin/decisions/ld/ld-030-implement-allocation-free-rsa-and-ecdsa-certificate-7b063572").docListItem()

        DocLink(title: "LD-031", destination: "doc:tarwin/decisions/ld/ld-031-enforce-certificate-purpose-through-the-x-509-extensions-6a2e05f1").docListItem()

        DocLink(title: "LD-032", destination: "doc:tarwin/decisions/ld/ld-032-enforce-x-509-certificate-serial-number-conformance-during-dc3f7d3b").docListItem()

        DocLink(title: "LD-033", destination: "doc:tarwin/decisions/ld/ld-033-enforce-the-25-3-signer-acceptance-matrix-as-fc2bf1d0").docListItem()

        DocLink(title: "LD-034", destination: "doc:tarwin/decisions/ld/ld-034-carry-the-exact-codesignatureinvalid-termination-cause-in-29f8e628").docListItem()

        DocLink(title: "LD-035", destination: "doc:tarwin/decisions/ld/ld-035-validate-an-empty-tirgpu-container-exactly-when-the-fec4b2bb").docListItem()

        DocLink(title: "LD-036", destination: "doc:tarwin/decisions/ld/ld-036-device-signed-native-image-admission-requires-note-6-1b6290d3").docListItem()

        DocLink(title: "LD-037", destination: "doc:tarwin/decisions/ld/ld-037-carry-exact-train-admission-refusal-causes-in-the-b385dcae").docListItem()

        DocLink(title: "LD-038", destination: "doc:tarwin/decisions/ld/ld-038-carry-exact-cpu-target-refusal-causes-in-admission-e94f6d81").docListItem()

        DocLink(title: "LD-039", destination: "doc:tarwin/decisions/ld/ld-039-enforce-zero-padding-in-every-elf-note-consumed-c4dc7d91").docListItem()

        DocLink(title: "LD-040", destination: "doc:tarwin/decisions/ld/ld-040-enforce-image-wire-note-placement-for-notes-1-0cbffd55").docListItem()

        DocLink(title: "LD-041", destination: "doc:tarwin/decisions/ld/ld-041-carry-exact-hybrid-signature-validity-outcomes-at-the-33330ea9").docListItem()

        DocLink(title: "LD-042", destination: "doc:tarwin/decisions/ld/ld-042-carry-exact-early-ridl-link-outcomes-at-the-97801921").docListItem()

        DocLink(title: "LD-043", destination: "doc:tarwin/decisions/ld/ld-043-validate-issuer-and-subject-unique-identifiers-as-strict-d155b2a9").docListItem()

        DocLink(title: "LD-044", destination: "doc:tarwin/decisions/ld/ld-044-recognize-strict-binary128-runtime-identifiers-0x0170-190f3b3a").docListItem()

        DocLink(title: "LD-045", destination: "doc:tarwin/decisions/ld/ld-045-expose-late-loaded-tls-reservation-as-a-cause-19ce3518").docListItem()

        DocLink(title: "LD-046", destination: "doc:tarwin/decisions/ld/ld-046-when-an-elf-section-table-is-present-every-f149efb8").docListItem()

        DocLink(title: "LD-047", destination: "doc:tarwin/decisions/ld/ld-047-reject-an-rsa-pss-algorithmidentifier-whose-parameters-b244326b").docListItem()

        DocLink(title: "LD-048", destination: "doc:tarwin/decisions/ld/ld-048-validate-the-complete-rv64-instruction-sequence-for-every-1383a97e").docListItem()

        DocLink(title: "LD-049", destination: "doc:tarwin/decisions/ld/ld-049-when-a-native-image-carries-ridlmeta-validate-the-c25b6901").docListItem()

        DocLink(title: "LD-050", destination: "doc:tarwin/decisions/ld/ld-050-validate-every-tld1-runtime-table-identifier-during-61c2fb1d").docListItem()

        DocLink(title: "LD-051", destination: "doc:tarwin/decisions/ld/ld-051-reject-a-certificate-carrying-a-critical-extension-other-2b3a96b9").docListItem()

        DocLink(title: "LD-052", destination: "doc:tarwin/decisions/ld/ld-052-validate-issuer-and-subject-names-as-x-501-5fa4aed9").docListItem()

        DocLink(title: "LD-053", destination: "doc:tarwin/decisions/ld/ld-053-validate-every-extension-object-identifier-as-minimal-base-adbce19f").docListItem()

        DocLink(title: "LD-054", destination: "doc:tarwin/decisions/ld/ld-054-validate-the-tirgpu-header-revision-byte-as-the-0a2014b7").docListItem()

        DocLink(title: "LD-055", destination: "doc:tarwin/decisions/ld/ld-055-reject-an-explicitly-encoded-false-basicconstraints-ca-385d3541").docListItem()

        DocLink(title: "LD-056", destination: "doc:tarwin/decisions/ld/ld-056-reject-an-explicitly-encoded-false-extension-critical-caf5f750").docListItem()

        DocLink(title: "LD-057", destination: "doc:tarwin/decisions/ld/ld-057-validate-every-present-tirdeps-tirbridge-or-tirrt-section-9165548b").docListItem()

        DocLink(title: "LD-058", destination: "doc:tarwin/decisions/ld/ld-058-require-an-shf-alloc-section-found-through-the-220ece33").docListItem()

        DocLink(title: "LD-059", destination: "doc:tarwin/decisions/ld/ld-059-reject-nonzero-bytes-in-elf-identification-indexes-9-a987ba7d").docListItem()

        DocLink(title: "LD-060", destination: "doc:tarwin/decisions/ld/ld-060-validate-the-container-structure-of-the-native-dynamic-acb5956d").docListItem()

        DocLink(title: "LD-061", destination: "doc:tarwin/decisions/ld/ld-061-validate-both-certificate-validity-time-contents-during-171cbab2").docListItem()

        DocLink(title: "LD-062", destination: "doc:tarwin/decisions/ld/ld-062-validate-the-target-section-and-extent-of-every-4656f7a7").docListItem()

        DocLink(title: "LD-063", destination: "doc:tarwin/decisions/ld/ld-063-validate-the-placement-of-every-dynamic-export-its-8195358c").docListItem()

        DocLink(title: "LD-064", destination: "doc:tarwin/decisions/ld/ld-064-validate-dynamic-table-placement-under-elf-allocation-61e0731b").docListItem()

        DocLink(title: "LD-065", destination: "doc:tarwin/decisions/ld/ld-065-admit-exported-data-objects-in-the-native-dynamic-3cf9fa17").docListItem()

        DocLink(title: "LD-066", destination: "doc:tarwin/decisions/ld/ld-066-when-a-note-tessera-section-is-present-validate-62438888").docListItem()

        DocLink(title: "LD-067", destination: "doc:tarwin/decisions/ld/ld-067-require-every-pt-note-file-extent-to-begin-102d2336").docListItem()

        DocLink(title: "LD-068", destination: "doc:tarwin/decisions/ld/ld-068-native-image-execution-admission-requires-the-installed-019979c3").docListItem()

        DocLink(title: "LD-069", destination: "doc:tarwin/decisions/ld/ld-069-validate-the-record-structure-of-a-present-eh-fe4d72b7").docListItem()

        DocLink(title: "LD-070", destination: "doc:tarwin/decisions/ld/ld-070-validate-the-version-byte-of-every-cie-record-bdcf54db").docListItem()

        DocLink(title: "LD-071", destination: "doc:tarwin/decisions/ld/ld-071-validate-that-every-fde-in-eh-frame-links-1592f86d").docListItem()

        DocLink(title: "LD-072", destination: "doc:tarwin/decisions/ld/ld-072-validate-the-decodable-structure-of-every-eh-frame-6fbcdf66").docListItem()

        DocLink(title: "LD-073", destination: "doc:tarwin/decisions/ld/ld-073-validate-the-eh-frame-hdr-binary-search-table-6ea7775f").docListItem()

        DocLink(title: "LD-074", destination: "doc:tarwin/decisions/ld/ld-074-validate-that-the-eh-frame-hdr-pointer-reaches-77b7de3b").docListItem()

        DocLink(title: "LD-075", destination: "doc:tarwin/decisions/ld/ld-075-require-the-return-address-signing-marker-in-aarch64-7b61f04e").docListItem()

        DocLink(title: "LD-076", destination: "doc:tarwin/decisions/ld/ld-076-decode-fde-content-under-the-linked-cie-s-2c1b7eab").docListItem()

        DocLink(title: "LD-077", destination: "doc:tarwin/decisions/ld/ld-077-validate-fde-augmentation-data-structure-when-the-linked-e3f284a9").docListItem()

        DocLink(title: "LD-078", destination: "doc:tarwin/decisions/ld/ld-078-validate-that-fde-initial-location-reaches-executable-code-7f64ad15").docListItem()

        DocLink(title: "LD-079", destination: "doc:tarwin/decisions/ld/ld-079-validate-the-lsda-pointer-in-augmented-fdes-when-e02ec14d").docListItem()

        DocLink(title: "LD-080", destination: "doc:tarwin/decisions/ld/ld-080-validate-the-lsda-header-at-every-validated-pointer-1e3cc0c7").docListItem()

        DocLink(title: "LD-081", destination: "doc:tarwin/decisions/ld/ld-081-validate-lsda-tables-at-every-validated-pointer-target-994bb37f").docListItem()

        DocLink(title: "LD-082", destination: "doc:tarwin/decisions/ld/ld-082-validate-call-site-references-a-nonzero-landing-pad-4ef3041f").docListItem()

        DocLink(title: "LD-083", destination: "doc:tarwin/decisions/ld/ld-083-validate-action-clause-references-a-positive-clause-type-d415c544").docListItem()

        DocLink(title: "LD-084", destination: "doc:tarwin/decisions/ld/ld-084-validate-filter-function-targets-every-referenced-filter-9b058e40").docListItem()

        DocLink(title: "LD-085", destination: "doc:tarwin/decisions/ld/ld-085-validate-binary-search-table-fde-references-every-entry-3541473f").docListItem()

        DocLink(title: "LD-086", destination: "doc:tarwin/decisions/ld/ld-086-validate-that-cfi-instruction-streams-decode-every-cie-7db6f919").docListItem()

        DocLink(title: "LD-087", destination: "doc:tarwin/decisions/ld/ld-087-validate-binary-search-table-location-keys-every-entry-df98bcda").docListItem()

        DocLink(title: "LD-088", destination: "doc:tarwin/decisions/ld/ld-088-validate-cfi-location-advancement-against-the-function-d0777a47").docListItem()

        DocLink(title: "LD-089", destination: "doc:tarwin/decisions/ld/ld-089-validate-personality-routine-pointers-a-p-augmentation-5fff3aab").docListItem()

        DocLink(title: "LD-090", destination: "doc:tarwin/decisions/ld/ld-090-correct-the-ld-076-augmentation-letter-walk-only-7c474193").docListItem()

        DocLink(title: "LD-129", destination: "doc:tarwin/decisions/ld/ld-129-validate-dw-cfa-set-loc-as-a-replacement-f2623d4e").docListItem()

        DocLink(title: "LD-130", destination: "doc:tarwin/decisions/ld/ld-130-carry-native-initializers-in-an-optional-non-loaded-9a3f4d00").docListItem()

        DocLink(title: "LD-131", destination: "doc:tarwin/decisions/ld/ld-131-apply-the-182-day-leaf-validity-ceiling-only-d6243aea").docListItem()

        DocLink(title: "LD-132", destination: "doc:tarwin/decisions/ld/ld-132-keep-loader-selected-image-placement-as-a-reservation-7b3b146d").docListItem()

        DocLink(title: "LD-133", destination: "doc:tarwin/decisions/ld/ld-133-plan-eager-dependency-closure-in-one-deterministic-9d67572b").docListItem()

        DocLink(title: "LD-091", destination: "doc:tarwin/decisions/ld/ld-091-validate-the-hybrid-envelope-certificate-chain-at-parse-2eb35aa8").docListItem()

        DocLink(title: "LD-092", destination: "doc:tarwin/decisions/ld/ld-092-wire-the-certificate-chainwork-scratch-through-every-882db1fb").docListItem()

        DocLink(title: "LD-093", destination: "doc:tarwin/decisions/ld/ld-093-add-the-knownruntimeidentifier-predicate-for-the-tvisa-26-5093e90e").docListItem()

        DocLink(title: "LD-094", destination: "doc:tarwin/decisions/ld/ld-094-validate-pinned-frame-and-witness-buffers-for-exact-47384418").docListItem()

        DocLink(title: "LD-095", destination: "doc:tarwin/decisions/ld/ld-095-complete-user-placement-select-the-library-reservation-7ea4dd11").docListItem()

        DocLink(title: "LD-096", destination: "doc:tarwin/decisions/ld/ld-096-admit-only-spec-named-cpu-target-baselines-with-5d2da4d7").docListItem()

        DocLink(title: "LD-097", destination: "doc:tarwin/decisions/ld/ld-097-guard-matchesw0baseline-against-wrapped-or-out-of-range-1b6f5934").docListItem()

        DocLink(title: "LD-098", destination: "doc:tarwin/decisions/ld/ld-098-carry-native-initializers-in-an-optional-non-loaded-37419dd8").docListItem()

        DocLink(title: "LD-099", destination: "doc:tarwin/decisions/ld/ld-099-apply-the-182-day-leaf-validity-ceiling-only-aa2ce6c7").docListItem()

        DocLink(title: "LD-100", destination: "doc:tarwin/decisions/ld/ld-100-keep-loader-selected-image-placement-as-a-reservation-e7d5669d").docListItem()

        DocLink(title: "LD-101", destination: "doc:tarwin/decisions/ld/ld-101-plan-eager-dependency-closure-in-one-deterministic-a472a50f").docListItem()

        DocLink(title: "LD-102", destination: "doc:tarwin/decisions/ld/ld-102-the-section-7-2-image-sharing-cache-is-b1e41a52").docListItem()

        DocLink(title: "LD-103", destination: "doc:tarwin/decisions/ld/ld-103-a-validated-initializer-plan-borrows-the-authenticated-492d3eda").docListItem()

        DocLink(title: "LD-104", destination: "doc:tarwin/decisions/ld/ld-104-pt-tls-memory-must-lie-in-exactly-one-0fd42008").docListItem()

        DocLink(title: "LD-105", destination: "doc:tarwin/decisions/ld/ld-105-nonempty-pt-gnu-relro-ranges-are-canonical-in-f73e600b").docListItem()

        DocLink(title: "LD-106", destination: "doc:tarwin/decisions/ld/ld-106-elf-note-placement-validation-keeps-only-the-lowest-b97b12e1").docListItem()

        DocLink(title: "LD-107", destination: "doc:tarwin/decisions/ld/ld-107-runtime-entry-identifier-admission-and-loader-write-set-69393958").docListItem()

        DocLink(title: "LD-108", destination: "doc:tarwin/decisions/ld/ld-108-signed-native-image-validation-exposes-21cf7f52").docListItem()

        DocLink(title: "LD-109", destination: "doc:tarwin/decisions/ld/ld-109-exception-table-validation-uses-caller-owned-scratch-sized-156aadcc").docListItem()

        DocLink(title: "LD-110", destination: "doc:tarwin/decisions/ld/ld-110-loader-certificate-revocation-never-materializes-a-1d6e66e0").docListItem()

        DocLink(title: "LD-111", destination: "doc:tarwin/decisions/ld/ld-111-the-loader-and-kernel-security-embedded-swift-gates-d260d871").docListItem()

        DocLink(title: "LD-112", destination: "doc:tarwin/decisions/ld/ld-112-libtessera-is-not-self-identifying-image-input-the-2ee155c7").docListItem()

        DocLink(title: "LD-113", destination: "doc:tarwin/decisions/ld/ld-113-native-image-authentication-is-a-single-fixed-storage-8ecb73e6").docListItem()

        DocLink(title: "LD-114", destination: "doc:tarwin/decisions/ld/ld-114-native-image-authentication-storage-is-sized-from-the-9446a92a").docListItem()

        DocLink(title: "LD-115", destination: "doc:tarwin/decisions/ld/ld-115-cpu-train-revocation-signer-matrix-checking-is-named-862fa612").docListItem()

        DocLink(title: "LD-116", destination: "doc:tarwin/decisions/ld/ld-116-image-installation-returns-the-exact-tirgpu-entry-count-49211a24").docListItem()

        DocLink(title: "LD-117", destination: "doc:tarwin/decisions/ld/ld-117-complete-execution-admission-reports-the-cause-of-a-f7ff3297").docListItem()

        DocLink(title: "LD-118", destination: "doc:tarwin/decisions/ld/ld-118-a-sealed-code-object-s-content-digest-is-5bcf6ca0").docListItem()

        DocLink(title: "LD-119", destination: "doc:tarwin/decisions/ld/ld-119-execution-admission-distinguishes-two-refusals-of-a-signed-cd7a4e75").docListItem()

        DocLink(title: "LD-120", destination: "doc:tarwin/decisions/ld/ld-120-the-state-of-a-loaded-image-instance-may-bc4fc2e1").docListItem()

        DocLink(title: "LD-121", destination: "doc:tarwin/decisions/ld/ld-121-execution-admission-returns-the-image-s-kernel-671ea93b").docListItem()

        DocLink(title: "LD-122", destination: "doc:tarwin/decisions/ld/ld-122-the-pager-names-a-loaded-image-instance-in-c4f9132f").docListItem()

        DocLink(title: "LD-123", destination: "doc:tarwin/decisions/ld/ld-123-on-the-hosted-machine-a-code-page-is-74b74355").docListItem()

        DocLink(title: "LD-124", destination: "doc:tarwin/decisions/ld/ld-124-hostedimageloader-space-cache-codesigning-composes-the-d8b3cd79").docListItem()

        DocLink(title: "LD-125", destination: "doc:tarwin/decisions/ld/ld-125-naming-an-image-and-paging-its-code-in-7b4cdfa8").docListItem()

        DocLink(title: "LD-126", destination: "doc:tarwin/decisions/ld/ld-126-a-process-s-entitlements-enter-the-protected-records-eec47e01").docListItem()

        DocLink(title: "LD-127", destination: "doc:tarwin/decisions/ld/ld-127-section-7-2-step-3-ends-with-relocated-5dadd499").docListItem()

        DocLink(title: "LD-128", destination: "doc:tarwin/decisions/ld/ld-128-the-spec-s-loader-conformance-row-section-34-9eaff6f1").docListItem()

        DocLink(title: "LD-135", destination: "doc:tarwin/decisions/ld/ld-135-section-7-2-step-3-maps-an-image-5959735e").docListItem()

        DocLink(title: "LD-136", destination: "doc:tarwin/decisions/ld/ld-136-section-7-2-step-3-orders-a-load-54fc25e4").docListItem()

        DocLink(title: "LD-137", destination: "doc:tarwin/decisions/ld/ld-137-sections-7-2-steps-3-to-5-11-8aa56239").docListItem()

        DocLink(title: "LD-138", destination: "doc:tarwin/decisions/ld/ld-138-section-7-2-s-last-paragraph-says-the-67a3ecd4").docListItem()

        DocLink(title: "LD-139", destination: "doc:tarwin/decisions/ld/ld-139-section-7-2-step-4-registers-an-image-499e47df").docListItem()

        DocLink(title: "LD-140", destination: "doc:tarwin/decisions/ld/ld-140-section-7-2-step-3-has-the-kernel-a74cc2b1").docListItem()

        DocLink(title: "LD-141", destination: "doc:tarwin/decisions/ld/ld-141-section-7-2-step-3-has-the-kernel-80376e7e").docListItem()

        DocLink(title: "LD-142", destination: "doc:tarwin/decisions/ld/ld-142-section-7-2-step-3-binds-an-image-75017d77").docListItem()

        DocLink(title: "LD-143", destination: "doc:tarwin/decisions/ld/ld-143-section-7-2-says-what-loading-an-image-a3cf700b").docListItem()

        DocLink(title: "LD-144", destination: "doc:tarwin/decisions/ld/ld-144-section-7-2-says-the-kernel-caches-verified-74046f86").docListItem()

        DocLink(title: "LD-145", destination: "doc:tarwin/decisions/ld/ld-145-section-7-2-gives-the-steps-of-a-825ba169").docListItem()

        DocLink(title: "LD-146", destination: "doc:tarwin/decisions/ld/ld-146-section-25-3-names-the-trust-stores-the-773f2934").docListItem()

        DocLink(title: "LD-147", destination: "doc:tarwin/decisions/ld/ld-147-section-34-1-asks-the-loader-and-code-76df1a28").docListItem()

        DocLink(title: "LD-148", destination: "doc:tarwin/decisions/ld/ld-148-initializelatetlsblocks-takes-caller-pinned-orderscratch-d1adff8b").docListItem()

        DocLink(title: "LD-149", destination: "doc:tarwin/decisions/ld/ld-149-processlatetls-tarwin-loader-loader-memory-sources-b90f0b47").docListItem()

        DocLink(title: "LD-150", destination: "doc:tarwin/decisions/ld/ld-150-processimageinstaller-finishload-context-is-the-process-51288724").docListItem()

        DocLink(title: "LD-151", destination: "doc:tarwin/decisions/ld/ld-151-catalogimageprovider-findexecutable-is-the-provider-s-one-04f20a77").docListItem()

        DocLink(title: "LD-152", destination: "doc:tarwin/decisions/ld/ld-152-kernelimagetrust-enrollpinnedroot-is-the-boot-time-9739f064").docListItem()

        DocLink(title: "LD-153", destination: "doc:tarwin/decisions/ld/ld-153-loaderbootsecuritystate-is-the-loader-s-one-reading-of-25e9b9c2").docListItem()

        DocLink(title: "LD-154", destination: "doc:tarwin/decisions/ld/ld-154-the-conformance-guest-carries-a-signed-native-image-884db47b").docListItem()

        DocLink(title: "LD-155", destination: "doc:tarwin/decisions/ld/ld-155-the-appendix-a-1-security-byte-is-decoded-0d04ef03").docListItem()

        DocLink(title: "LD-156", destination: "doc:tarwin/decisions/ld/ld-156-tarwinloaderlinking-tarwin-loader-linking-is-the-separate-d5698ae0").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
