import DocKit

/// Navigation for the `BO` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "BO decision shard", path: "tarwin/decisions/shards/bo")
enum DecisionShardBO {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("BO decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 148 Tarwin implementation decision pages whose identifier prefix is BO.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "BO-150", destination: "doc:tarwin/decisions/bo/bo-150-the-measured-kernel-extent-also-proves-the-virtual-961e9df0").docListItem()

        DocLink(title: "BO-149", destination: "doc:tarwin/decisions/bo/bo-149-the-early-boot-composition-admits-the-kernel-image-fe9acac5").docListItem()

        DocLink(title: "BO-148", destination: "doc:tarwin/decisions/bo/bo-148-every-production-bytesource-and-bytebuffer-witness-in-024894c5").docListItem()

        DocLink(title: "BO-147", destination: "doc:tarwin/decisions/bo/bo-147-processor-publication-is-bound-not-only-to-consumption-e0973d35").docListItem()

        DocLink(title: "BO-146", destination: "doc:tarwin/decisions/bo/bo-146-the-pinned-event-log-and-boot-set-bytes-044b8529").docListItem()

        DocLink(title: "BO-145", destination: "doc:tarwin/decisions/bo/bo-145-processor-publication-of-a-population-with-secondary-92cce1e5").docListItem()

        DocLink(title: "BO-144", destination: "doc:tarwin/decisions/bo/bo-144-the-device-mapping-planner-s-unmapped-page-beneath-d8e5e3fb").docListItem()

        DocLink(title: "BO-143", destination: "doc:tarwin/decisions/bo/bo-143-the-developer-mode-measurement-s-position-is-adjacency-e96aaf10").docListItem()

        DocLink(title: "BO-142", destination: "doc:tarwin/decisions/bo/bo-142-the-aarch64-and-rv64-transport-specific-startup-drives-38fac828").docListItem()

        DocLink(title: "BO-141", destination: "doc:tarwin/decisions/bo/bo-141-aarch64-and-rv64-startup-have-transport-specific-ae04168e").docListItem()

        DocLink(title: "BO-139", destination: "doc:tarwin/decisions/bo/bo-139-the-x64-secondary-entry-trampoline-page-is-admitted-735e1b64").docListItem()

        DocLink(title: "BO-140", destination: "doc:tarwin/decisions/bo/bo-140-x64-startup-has-transport-specific-composition-drives-that-64e725e0").docListItem()

        DocLink(title: "BO-135", destination: "doc:tarwin/decisions/bo/bo-135-aarch64-psci-mechanism-admission-binds-its-complete-7dfe0de5").docListItem()

        DocLink(title: "BO-136", destination: "doc:tarwin/decisions/bo/bo-136-processor-publication-output-is-bound-to-the-early-ea68b87d").docListItem()

        DocLink(title: "BO-137", destination: "doc:tarwin/decisions/bo/bo-137-processor-inventory-output-scratch-is-bound-to-the-6205b629").docListItem()

        DocLink(title: "BO-138", destination: "doc:tarwin/decisions/bo/bo-138-the-startup-controller-s-mutable-state-scratch-is-a4835987").docListItem()

        DocLink(title: "BO-134", destination: "doc:tarwin/decisions/bo/bo-134-x64-multiprocessor-wakeup-discovery-carries-the-exact-f63adbb5").docListItem()

        DocLink(title: "BO-133", destination: "doc:tarwin/decisions/bo/bo-133-acpi-processor-inventory-admission-binds-the-complete-8d67ece7").docListItem()

        DocLink(title: "BO-132", destination: "doc:tarwin/decisions/bo/bo-132-device-tree-processor-inventory-admission-binds-the-dfd45edc").docListItem()

        DocLink(title: "BO-131", destination: "doc:tarwin/decisions/bo/bo-131-uefi-runtime-service-admission-binds-checksum-validation-2e586423").docListItem()

        DocLink(title: "BO-130", destination: "doc:tarwin/decisions/bo/bo-130-uefiruntimeservicecaller-is-the-serialized-invocation-29ed2496").docListItem()

        DocLink(title: "BO-129", destination: "doc:tarwin/decisions/bo/bo-129-kernel-heap-establishment-requires-admitted-measured-boot-1a695f02").docListItem()

        DocLink(title: "BO-128", destination: "doc:tarwin/decisions/bo/bo-128-kernel-heap-establishment-requires-the-boot-seed-s-bba64eac").docListItem()

        DocLink(title: "BO-127", destination: "doc:tarwin/decisions/bo/bo-127-the-early-boot-composition-binds-measured-boot-evidence-576dea33").docListItem()

        DocLink(title: "BO-126", destination: "doc:tarwin/decisions/bo/bo-126-rv64-processor-publication-over-the-sbi-hsm-hart-9aaf5037").docListItem()

        DocLink(title: "BO-125", destination: "doc:tarwin/decisions/bo/bo-125-rv64sbihartstarttransaction-is-the-composition-owned-rv64-eea23108").docListItem()

        DocLink(title: "BO-124", destination: "doc:tarwin/decisions/bo/bo-124-aarch64-processor-publication-over-the-psci-cpu-on-2530156d").docListItem()

        DocLink(title: "BO-123", destination: "doc:tarwin/decisions/bo/bo-123-earlybootcomposition-admithandoff-requires-the-receiving-6c226f93").docListItem()

        DocLink(title: "BO-122", destination: "doc:tarwin/decisions/bo/bo-122-boot-entropy-admission-and-seed-ownership-are-separate-f666abd6").docListItem()

        DocLink(title: "BO-121", destination: "doc:tarwin/decisions/bo/bo-121-earlybootcomposition-establishmemoryinventory-now-6f3441f3").docListItem()

        DocLink(title: "BO-120", destination: "doc:tarwin/decisions/bo/bo-120-earlybootcomposition-binds-kernel-heap-establishment-to-f3805b36").docListItem()

        DocLink(title: "BO-119", destination: "doc:tarwin/decisions/bo/bo-119-earlybootcomposition-drivesecondarystartup-is-the-9093655e").docListItem()

        DocLink(title: "BO-118", destination: "doc:tarwin/decisions/bo/bo-118-drivesecondarycpustartup-is-the-boot-composition-s-one-at-ad93456c").docListItem()

        DocLink(title: "BO-117", destination: "doc:tarwin/decisions/bo/bo-117-x64initsipisipitransaction-is-the-composition-owned-d7a2e638").docListItem()

        DocLink(title: "BO-116", destination: "doc:tarwin/decisions/bo/bo-116-x64wakeupmailboxtransaction-is-the-composition-owned-x64-021ec6de").docListItem()

        DocLink(title: "BO-115", destination: "doc:tarwin/decisions/bo/bo-115-earlybootcomposition-binds-x64-publication-over-the-acpi-12e966ed").docListItem()

        DocLink(title: "BO-114", destination: "doc:tarwin/decisions/bo/bo-114-the-x64-multiprocessor-wakeup-mailbox-becomes-boot-2cc18185").docListItem()

        DocLink(title: "BO-112", destination: "doc:tarwin/decisions/bo/bo-112-earlybootcomposition-binds-x64-processor-publication-to-deb8a650").docListItem()

        DocLink(title: "BO-113", destination: "doc:tarwin/decisions/bo/bo-113-device-tree-processor-inventory-admission-has-the-checked-8d33ffc3").docListItem()

        DocLink(title: "BO-111", destination: "doc:tarwin/decisions/bo/bo-111-earlybootcomposition-binds-uefi-runtime-service-admission-9329355a").docListItem()

        DocLink(title: "BO-110", destination: "doc:tarwin/decisions/bo/bo-110-earlybootcomposition-is-the-kernel-s-one-machine-reaching-cfb7ee9b").docListItem()

        DocLink(title: "BO-109", destination: "doc:tarwin/decisions/bo/bo-109-5-1-with-im-044-machine-wide-capability-fed585fc").docListItem()

        DocLink(title: "BO-001", destination: "doc:tarwin/decisions/bo/bo-001-use-tbib-revision-1-check-producer-train-against-2270070f").docListItem()

        DocLink(title: "BO-002", destination: "doc:tarwin/decisions/bo/bo-002-persist-slot-choice-and-attempt-decrement-before-boot-acaa54ae").docListItem()

        DocLink(title: "BO-003", destination: "doc:tarwin/decisions/bo/bo-003-in-the-fixed-w1-pcr-profile-replay-the-e73c7a77").docListItem()

        DocLink(title: "BO-004", destination: "doc:tarwin/decisions/bo/bo-004-advance-the-pinned-tpm-counter-to-an-independently-ce9fea77").docListItem()

        DocLink(title: "BO-005", destination: "doc:tarwin/decisions/bo/bo-005-seed-tarboot-s-own-placement-generator-from-one-5c5400c4").docListItem()

        DocLink(title: "BO-011", destination: "doc:tarwin/decisions/bo/bo-011-encode-protected-slot-state-as-exactly-16-bytes-17fb3af0").docListItem()

        DocLink(title: "BO-010", destination: "doc:tarwin/decisions/bo/bo-010-encode-release-boot-json-as-the-closed-canonical-07adb0e1").docListItem()

        DocLink(title: "BO-012", destination: "doc:tarwin/decisions/bo/bo-012-provision-the-tpm-protected-slot-object-as-a-53fa30ef").docListItem()

        DocLink(title: "BO-013", destination: "doc:tarwin/decisions/bo/bo-013-on-dice-platforms-derive-the-next-cdi-as-5a965e48").docListItem()

        DocLink(title: "BO-014", destination: "doc:tarwin/decisions/bo/bo-014-arm-an-inactive-slot-update-only-after-its-238ee097").docListItem()

        DocLink(title: "BO-015", destination: "doc:tarwin/decisions/bo/bo-015-for-a-raw-soc-payload-compose-the-appendix-f0eb79b3").docListItem()

        DocLink(title: "BO-016", destination: "doc:tarwin/decisions/bo/bo-016-tarwin-s-boot-time-recovery-key-combination-is-8af18d2a").docListItem()

        DocLink(title: "BO-017", destination: "doc:tarwin/decisions/bo/bo-017-the-required-boot-set-member-spellings-are-kernel-d1706786").docListItem()

        DocLink(title: "BO-018", destination: "doc:tarwin/decisions/bo/bo-018-a-revision-1-tbib-is-bootable-only-with-7c2c4be2").docListItem()

        DocLink(title: "BO-019", destination: "doc:tarwin/decisions/bo/bo-019-admit-an-authenticated-release-boot-configuration-only-43f1f719").docListItem()

        DocLink(title: "BO-020", destination: "doc:tarwin/decisions/bo/bo-020-authenticate-a-full-boot-set-in-one-scan-c0a76b18").docListItem()

        DocLink(title: "BO-021", destination: "doc:tarwin/decisions/bo/bo-021-x64-boot-admission-uses-a-36-word-little-10322a9e").docListItem()

        DocLink(title: "BO-022", destination: "doc:tarwin/decisions/bo/bo-022-a-selected-but-unauthenticated-or-inadmissible-boot-set-fe230b6c").docListItem()

        DocLink(title: "BO-023", destination: "doc:tarwin/decisions/bo/bo-023-on-uefi-the-normal-boot-set-objects-are-3ea9f3eb").docListItem()

        DocLink(title: "BO-035", destination: "doc:tarwin/decisions/bo/bo-035-the-uefi-recovery-boot-set-is-the-absolute-3f49efb1").docListItem()

        DocLink(title: "BO-036", destination: "doc:tarwin/decisions/bo/bo-036-a-persistent-recovery-request-is-byte-10-of-ebe037b2").docListItem()

        DocLink(title: "BO-037", destination: "doc:tarwin/decisions/bo/bo-037-a-uefi-measured-kernel-handoff-is-published-only-d272b59a").docListItem()

        DocLink(title: "BO-038", destination: "doc:tarwin/decisions/bo/bo-038-aarch64-boot-time-cpu-admission-decodes-an-exact-eab93192").docListItem()

        DocLink(title: "BO-039", destination: "doc:tarwin/decisions/bo/bo-039-x64-boot-time-cpu-admission-decodes-bo-021-e86b7b55").docListItem()

        DocLink(title: "BO-040", destination: "doc:tarwin/decisions/bo/bo-040-freestanding-uefi-diagnostics-carry-their-compiler-runtime-2832f685").docListItem()

        DocLink(title: "BO-041", destination: "doc:tarwin/decisions/bo/bo-041-rv64-boot-time-cpu-admission-decodes-the-architecture-f4a7542b").docListItem()

        DocLink(title: "BO-042", destination: "doc:tarwin/decisions/bo/bo-042-protected-slot-state-its-revision-1-byte-encoding-d996e4d1").docListItem()

        DocLink(title: "BO-043", destination: "doc:tarwin/decisions/bo/bo-043-kernel-control-transfer-is-a-separate-proof-composition-1d39479e").docListItem()

        DocLink(title: "BO-044", destination: "doc:tarwin/decisions/bo/bo-044-boot-set-device-tree-overlays-live-in-the-543c389a").docListItem()

        DocLink(title: "BO-045", destination: "doc:tarwin/decisions/bo/bo-045-measured-kernel-preparation-includes-a-mandatory-post-2837c7d0").docListItem()

        DocLink(title: "BO-024", destination: "doc:tarwin/decisions/bo/bo-024-raw-soc-kernel-placement-derives-its-byte-extent-e850f8f9").docListItem()

        DocLink(title: "BO-025", destination: "doc:tarwin/decisions/bo/bo-025-tarboot-carries-its-own-no-allocation-boot-half-94995be8").docListItem()

        DocLink(title: "BO-026", destination: "doc:tarwin/decisions/bo/bo-026-boot-set-member-authentication-uses-tarboot-s-own-5dff26e1").docListItem()

        DocLink(title: "BO-027", destination: "doc:tarwin/decisions/bo/bo-027-kernel-image-preparation-is-a-proof-carrying-composition-41dfae02").docListItem()

        DocLink(title: "BO-028", destination: "doc:tarwin/decisions/bo/bo-028-uefi-handoff-composition-publishes-the-exact-measured-38319b45").docListItem()

        DocLink(title: "BO-029", destination: "doc:tarwin/decisions/bo/bo-029-raw-soc-measured-kernel-preparation-uses-one-synchronous-1b5357e7").docListItem()

        DocLink(title: "BO-030", destination: "doc:tarwin/decisions/bo/bo-030-measurement-and-installation-proofs-carry-the-exact-584e1dc8").docListItem()

        DocLink(title: "BO-031", destination: "doc:tarwin/decisions/bo/bo-031-measured-kernel-preparation-requires-a-platformadmission-9ded15c9").docListItem()

        DocLink(title: "BO-032", destination: "doc:tarwin/decisions/bo/bo-032-kernel-handoff-publication-requires-an-architecture-tagged-04092a2c").docListItem()

        DocLink(title: "BO-034", destination: "doc:tarwin/decisions/bo/bo-034-boot-set-early-images-are-admitted-as-native-f4a63ec2").docListItem()

        DocLink(title: "BO-033", destination: "doc:tarwin/decisions/bo/bo-033-pt-tls-and-pt-gnu-relro-are-singular-ce5ffce9").docListItem()

        DocLink(title: "BO-093", destination: "doc:tarwin/decisions/bo/bo-093-the-boot-path-test-kernel-s-x64-entry-36f2654b").docListItem()

        DocLink(title: "BO-094", destination: "doc:tarwin/decisions/bo/bo-094-the-qemu-platform-stand-in-also-builds-for-74aeba95").docListItem()

        DocLink(title: "BO-006", destination: "doc:tarwin/decisions/bo/bo-006-validate-the-x64-kernel-entry-cpu-invariant-from-e78c25eb").docListItem()

        DocLink(title: "BO-007", destination: "doc:tarwin/decisions/bo/bo-007-validate-x64-kernel-entry-control-evidence-and-the-9a433c3e").docListItem()

        DocLink(title: "BO-008", destination: "doc:tarwin/decisions/bo/bo-008-validate-rv64-kernel-entry-state-from-atomic-handoff-e023ef39").docListItem()

        DocLink(title: "BO-009", destination: "doc:tarwin/decisions/bo/bo-009-validate-aarch64-kernel-entry-state-from-atomic-handoff-c63f222c").docListItem()

        DocLink(title: "BO-046", destination: "doc:tarwin/decisions/bo/bo-046-uefi-acpi-version-evidence-comes-from-the-sole-daf5b115").docListItem()

        DocLink(title: "BO-047", destination: "doc:tarwin/decisions/bo/bo-047-the-complete-uefi-boot-composition-is-one-fail-c6b8ef19").docListItem()

        DocLink(title: "BO-048", destination: "doc:tarwin/decisions/bo/bo-048-the-boot-set-s-signature-travels-beside-the-f66f4788").docListItem()

        DocLink(title: "BO-049", destination: "doc:tarwin/decisions/bo/bo-049-a-uefi-boot-set-archive-and-its-detached-9e1b808e").docListItem()

        DocLink(title: "BO-050", destination: "doc:tarwin/decisions/bo/bo-050-tarboot-raises-the-four-section-35-boot-diagnostics-5b12db01").docListItem()

        DocLink(title: "BO-051", destination: "doc:tarwin/decisions/bo/bo-051-a-soc-boot-chain-names-the-boot-sets-f1254220").docListItem()

        DocLink(title: "BO-052", destination: "doc:tarwin/decisions/bo/bo-052-tarboot-authenticates-the-kernel-image-s-own-section-2829722b").docListItem()

        DocLink(title: "BO-054", destination: "doc:tarwin/decisions/bo/bo-054-a-raw-tarboot-payload-drives-the-soc-s-1b31763a").docListItem()

        DocLink(title: "BO-055", destination: "doc:tarwin/decisions/bo/bo-055-the-raw-tarboot-payload-for-aarch64-soc-chains-19537e1b").docListItem()

        DocLink(title: "BO-056", destination: "doc:tarwin/decisions/bo/bo-056-on-uefi-platforms-tarboot-answers-section-5-2-b647764d").docListItem()

        DocLink(title: "BO-057", destination: "doc:tarwin/decisions/bo/bo-057-the-pe32-uefi-tarboot-application-is-tarboot-uefi-1cbed144").docListItem()

        DocLink(title: "BO-058", destination: "doc:tarwin/decisions/bo/bo-058-on-uefi-systems-the-section-5-2-boot-c352f082").docListItem()

        DocLink(title: "BO-059", destination: "doc:tarwin/decisions/bo/bo-059-tarboot-admits-the-svec-requirement-of-the-kernel-e70b2869").docListItem()

        DocLink(title: "BO-060", destination: "doc:tarwin/decisions/bo/bo-060-the-measured-boot-event-log-a-raw-payload-9545f9aa").docListItem()

        DocLink(title: "BO-061", destination: "doc:tarwin/decisions/bo/bo-061-a-boot-set-is-packed-by-tarboot-set-03675487").docListItem()

        DocLink(title: "BO-062", destination: "doc:tarwin/decisions/bo/bo-062-a-boot-set-refused-after-selection-ends-that-7636e4e8").docListItem()

        DocLink(title: "BO-063", destination: "doc:tarwin/decisions/bo/bo-063-every-module-of-both-tarboot-programs-and-the-09e68310").docListItem()

        DocLink(title: "BO-064", destination: "doc:tarwin/decisions/bo/bo-064-tarboot-draws-the-kernel-s-virtual-base-from-ba0a5b66").docListItem()

        DocLink(title: "BO-065", destination: "doc:tarwin/decisions/bo/bo-065-tarboot-soc-qemu-tarwin-sh-proves-milestone-w0-188942d2").docListItem()

        DocLink(title: "BO-066", destination: "doc:tarwin/decisions/bo/bo-066-the-uefi-application-is-proven-on-qemu-by-c4b5df57").docListItem()

        DocLink(title: "BO-067", destination: "doc:tarwin/decisions/bo/bo-067-under-firmware-the-anti-rollback-counter-is-written-708d6af7").docListItem()

        DocLink(title: "BO-068", destination: "doc:tarwin/decisions/bo/bo-068-the-raw-payload-exists-for-rv64-tarboot-soc-44db3c2d").docListItem()

        DocLink(title: "BO-069", destination: "doc:tarwin/decisions/bo/bo-069-the-pe32-application-exists-for-x64-tarboot-uefi-3c1ad0ab").docListItem()

        DocLink(title: "BO-070", destination: "doc:tarwin/decisions/bo/bo-070-device-tree-overlays-of-a-boot-set-are-3c67e916").docListItem()

        DocLink(title: "BO-071", destination: "doc:tarwin/decisions/bo/bo-071-the-pe32-application-exists-for-rv64-tarboot-uefi-617810f5").docListItem()

        DocLink(title: "BO-072", destination: "doc:tarwin/decisions/bo/bo-072-section-5-1-s-rv64-row-aia-ssaia-90406789").docListItem()

        DocLink(title: "BO-073", destination: "doc:tarwin/decisions/bo/bo-073-on-uefi-systems-a-ufs-boot-device-is-c961ca15").docListItem()

        DocLink(title: "BO-074", destination: "doc:tarwin/decisions/bo/bo-074-a-kernel-checks-the-measured-boot-event-log-2c84e396").docListItem()

        DocLink(title: "BO-075", destination: "doc:tarwin/decisions/bo/bo-075-the-boot-test-kernel-of-the-qemu-boot-d69fdb85").docListItem()

        DocLink(title: "BO-076", destination: "doc:tarwin/decisions/bo/bo-076-section-5-1-s-rv64-row-zicfiss-and-13d5e6af").docListItem()

        DocLink(title: "BO-077", destination: "doc:tarwin/decisions/bo/bo-077-the-security-state-of-the-boot-information-block-31660872").docListItem()

        DocLink(title: "BO-078", destination: "doc:tarwin/decisions/bo/bo-078-on-a-soc-boot-chain-the-recovery-key-62bf82b9").docListItem()

        DocLink(title: "BO-079", destination: "doc:tarwin/decisions/bo/bo-079-tarboot-s-rv64-images-the-raw-payload-and-4aba3375").docListItem()

        DocLink(title: "BO-080", destination: "doc:tarwin/decisions/bo/bo-080-on-the-raw-payload-a-soc-secure-element-92253039").docListItem()

        DocLink(title: "BO-081", destination: "doc:tarwin/decisions/bo/bo-081-tarboot-gives-the-kernel-a-panic-record-region-0a371788").docListItem()

        DocLink(title: "BO-082", destination: "doc:tarwin/decisions/bo/bo-082-the-framebuffer-description-of-the-boot-information-block-11493f8e").docListItem()

        DocLink(title: "BO-083", destination: "doc:tarwin/decisions/bo/bo-083-on-a-uefi-machine-the-installed-memory-that-507abc09").docListItem()

        DocLink(title: "BO-084", destination: "doc:tarwin/decisions/bo/bo-084-tarboot-uefi-qemu-tarwin-sh-repeats-the-proof-007e57de").docListItem()

        DocLink(title: "BO-085", destination: "doc:tarwin/decisions/bo/bo-085-tarboot-s-copy-of-the-kernel-loader-s-ccf8726d").docListItem()

        DocLink(title: "BO-086", destination: "doc:tarwin/decisions/bo/bo-086-the-uefi-application-writes-tarboot-kernel-measured-and-eb67c50a").docListItem()

        DocLink(title: "BO-087", destination: "doc:tarwin/decisions/bo/bo-087-the-trusted-cpu-feature-set-tarboot-uses-for-ca67832b").docListItem()

        DocLink(title: "BO-088", destination: "doc:tarwin/decisions/bo/bo-088-on-x64-the-complete-avx-512-closure-of-7bb3288b").docListItem()

        DocLink(title: "BO-089", destination: "doc:tarwin/decisions/bo/bo-089-on-x64-the-complete-amx-closure-of-the-e3439abd").docListItem()

        DocLink(title: "BO-090", destination: "doc:tarwin/decisions/bo/bo-090-a-debug-image-s-early-console-is-the-9a452ac0").docListItem()

        DocLink(title: "BO-091", destination: "doc:tarwin/decisions/bo/bo-091-the-boot-splash-is-a-static-procedural-image-c9e85247").docListItem()

        DocLink(title: "BO-095", destination: "doc:tarwin/decisions/bo/bo-095-train-26-11-1-assigns-tbib-command-option-adb7b0a4").docListItem()

        DocLink(title: "BO-096", destination: "doc:tarwin/decisions/bo/bo-096-kernel-boot-handoff-completeness-in-tarwinbootopts-goes-d2762871").docListItem()

        DocLink(title: "BO-097", destination: "doc:tarwin/decisions/bo/bo-097-staged-kernel-placement-draws-from-sorted-valid-non-6973057f").docListItem()

        DocLink(title: "BO-098", destination: "doc:tarwin/decisions/bo/bo-098-a-uefi-machine-whose-firmware-publishes-a-flattened-b11a61ca").docListItem()

        DocLink(title: "BO-099", destination: "doc:tarwin/decisions/bo/bo-099-kernel-boot-handoff-validation-requires-every-nonzero-4a5330b7").docListItem()

        DocLink(title: "BO-100", destination: "doc:tarwin/decisions/bo/bo-100-the-x64-processor-evidence-snapshot-is-widened-once-e8334448").docListItem()

        DocLink(title: "BO-101", destination: "doc:tarwin/decisions/bo/bo-101-boot-handoff-ownership-coverage-is-an-extent-covering-ad75c880").docListItem()

        DocLink(title: "BO-102", destination: "doc:tarwin/decisions/bo/bo-102-the-tpm-crb-transport-is-locality-zero-only-7a62025e").docListItem()

        DocLink(title: "BO-103", destination: "doc:tarwin/decisions/bo/bo-103-kernel-cpu-publication-is-all-or-nothing-and-da2b5c56").docListItem()

        DocLink(title: "BO-104", destination: "doc:tarwin/decisions/bo/bo-104-structural-handoff-admission-has-a-checked-api-through-0dade4c1").docListItem()

        DocLink(title: "BO-105", destination: "doc:tarwin/decisions/bo/bo-105-kernel-heap-establishment-is-planned-as-one-upper-614fe3ea").docListItem()

        DocLink(title: "BO-106", destination: "doc:tarwin/decisions/bo/bo-106-the-kernel-s-use-of-firmware-runtime-services-63ff380e").docListItem()

        DocLink(title: "BO-107", destination: "doc:tarwin/decisions/bo/bo-107-kernel-acpi-processor-discovery-revalidates-the-rsdp-xsdt-0b6250fa").docListItem()

        DocLink(title: "BO-108", destination: "doc:tarwin/decisions/bo/bo-108-x64-multiprocessor-wakeup-admission-accepts-only-the-exact-2228a40f").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
