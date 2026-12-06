import DocKit

/// Navigation for the `UP` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "UP decision shard", path: "tarwin/decisions/shards/up")
enum DecisionShardUP {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("UP decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 79 Tarwin implementation decision pages whose identifier prefix is UP.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "UP-080", destination: "doc:tarwin/decisions/up/up-080-trb1-is-the-fixed-release-family-inventory-of-c6e3ca99").docListItem()

        DocLink(title: "UP-079", destination: "doc:tarwin/decisions/up/up-079-tira-member-payload-extents-are-independent-members-in-cf10ee55").docListItem()

        DocLink(title: "UP-078", destination: "doc:tarwin/decisions/up/up-078-mutablevolumeimagefile-holds-one-exclusive-advisory-lock-7adad89a").docListItem()

        DocLink(title: "UP-077", destination: "doc:tarwin/decisions/up/up-077-traindirectory-holds-one-exclusive-advisory-lock-of-the-2882bae2").docListItem()

        DocLink(title: "UP-076", destination: "doc:tarwin/decisions/up/up-076-traindirectory-s-withdrawal-classifies-a-train-edition-13f2a6e6").docListItem()

        DocLink(title: "UP-075", destination: "doc:tarwin/decisions/up/up-075-traindirectory-s-withdrawal-is-durable-before-it-answers-de45f728").docListItem()

        DocLink(title: "UP-074", destination: "doc:tarwin/decisions/up/up-074-the-previous-train-s-kernel-and-system-call-e7e52875").docListItem()

        DocLink(title: "UP-072", destination: "doc:tarwin/decisions/up/up-072-checkchangelog-refuses-a-log-whose-bytes-are-not-503533b0").docListItem()

        DocLink(title: "UP-070", destination: "doc:tarwin/decisions/up/up-070-a-post-manifest-artifact-refused-as-damaged-short-dabcaad5").docListItem()

        DocLink(title: "UP-071", destination: "doc:tarwin/decisions/up/up-071-a-train-publication-accepts-at-most-the-52-4e0d1aed").docListItem()

        DocLink(title: "UP-069", destination: "doc:tarwin/decisions/up/up-069-filetraindownloadbacking-tessera-node-stagingbytes-695999d6").docListItem()

        DocLink(title: "UP-068", destination: "doc:tarwin/decisions/up/up-068-tarwin-train-publish-fat-volume-treats-output-as-4e283c12").docListItem()

        DocLink(title: "UP-067", destination: "doc:tarwin/decisions/up/up-067-a-train-may-be-published-directly-onto-fat-daf2bfa8").docListItem()

        DocLink(title: "UP-056", destination: "doc:tarwin/decisions/up/up-056-the-update-service-s-trainconnection-over-the-network-d1efd1d5").docListItem()

        DocLink(title: "UP-001", destination: "doc:tarwin/decisions/up/up-001-the-update-path-takes-the-downloaded-manifest-boot-9b8df692").docListItem()

        DocLink(title: "UP-002", destination: "doc:tarwin/decisions/up/up-002-a-train-is-described-by-a-fixed-512-5af867b6").docListItem()

        DocLink(title: "UP-003", destination: "doc:tarwin/decisions/up/up-003-the-system-image-delta-is-a-tdlt-revision-c1b53390").docListItem()

        DocLink(title: "UP-004", destination: "doc:tarwin/decisions/up/up-004-installation-refuses-a-train-that-is-not-newer-48f03be5").docListItem()

        DocLink(title: "UP-005", destination: "doc:tarwin/decisions/up/up-005-anti-rollback-and-signature-checks-for-a-downloaded-3adec748").docListItem()

        DocLink(title: "UP-006", destination: "doc:tarwin/decisions/up/up-006-installation-refuses-a-train-whose-twelve-driver-api-d09c5978").docListItem()

        DocLink(title: "UP-007", destination: "doc:tarwin/decisions/up/up-007-the-switch-to-an-installed-train-is-decided-1fb9afab").docListItem()

        DocLink(title: "UP-008", destination: "doc:tarwin/decisions/up/up-008-live-activation-mounts-the-new-snapshot-by-trfs-7e2282fb").docListItem()

        DocLink(title: "UP-009", destination: "doc:tarwin/decisions/up/up-009-each-process-holds-a-generation-checked-binding-to-4802cf85").docListItem()

        DocLink(title: "UP-010", destination: "doc:tarwin/decisions/up/up-010-soft-reboot-checks-eligibility-and-that-the-target-aa9e66cc").docListItem()

        DocLink(title: "UP-011", destination: "doc:tarwin/decisions/up/up-011-a-soft-reboot-that-fails-before-pcr-12-83a2f961").docListItem()

        DocLink(title: "UP-012", destination: "doc:tarwin/decisions/up/up-012-the-kernel-consumes-one-try-of-the-target-ab25ff5f").docListItem()

        DocLink(title: "UP-013", destination: "doc:tarwin/decisions/up/up-013-the-soft-reboot-boot-information-block-carries-the-e80c5011").docListItem()

        DocLink(title: "UP-014", destination: "doc:tarwin/decisions/up/up-014-the-three-second-target-is-evaluated-as-servicesrunning-ddf63003").docListItem()

        DocLink(title: "UP-015", destination: "doc:tarwin/decisions/up/up-015-tarwin-changes-md-is-checked-by-a-single-8e195e22").docListItem()

        DocLink(title: "UP-016", destination: "doc:tarwin/decisions/up/up-016-hypervisor-domain-compatibility-follows-libtessera-2-5-7bade187").docListItem()

        DocLink(title: "UP-017", destination: "doc:tarwin/decisions/up/up-017-the-package-carries-its-own-allocation-free-sha-cce9083c").docListItem()

        DocLink(title: "UP-018", destination: "doc:tarwin/decisions/up/up-018-trfsslotvolumes-applies-a-delta-to-the-inactive-slot-d1563125").docListItem()

        DocLink(title: "UP-019", destination: "doc:tarwin/decisions/up/up-019-updatemeasurements-holds-the-tpm-port-the-boot-information-8dd5cd1d").docListItem()

        DocLink(title: "UP-020", destination: "doc:tarwin/decisions/up/up-020-soft-reboot-uses-one-contiguous-page-aligned-physical-302367ac").docListItem()

        DocLink(title: "UP-021", destination: "doc:tarwin/decisions/up/up-021-the-reserved-trampoline-is-position-independent-stackless-c3ac52c6").docListItem()

        DocLink(title: "UP-022", destination: "doc:tarwin/decisions/up/up-022-tests-softrebootprobe-is-the-on-target-check-of-ef0e2853").docListItem()

        DocLink(title: "UP-023", destination: "doc:tarwin/decisions/up/up-023-the-update-service-s-transfer-is-traindownload-the-a764f38c").docListItem()

        DocLink(title: "UP-024", destination: "doc:tarwin/decisions/up/up-024-applydownloadedtrain-installs-a-completed-download-with-b1490eb0").docListItem()

        DocLink(title: "UP-025", destination: "doc:tarwin/decisions/up/up-025-tarwin-changes-check-yy-m-w-path-is-eb4e2e0a").docListItem()

        DocLink(title: "UP-026", destination: "doc:tarwin/decisions/up/up-026-superseded-by-up-027-69a908b9").docListItem()

        DocLink(title: "UP-027", destination: "doc:tarwin/decisions/up/up-027-a-slot-s-boot-set-is-the-two-d5f3c3c3").docListItem()

        DocLink(title: "UP-028", destination: "doc:tarwin/decisions/up/up-028-a-train-is-published-once-for-each-slot-b6796f08").docListItem()

        DocLink(title: "UP-029", destination: "doc:tarwin/decisions/up/up-029-platformtrainauthority-target-tarwinupdateauthority-is-the-df6e7c8c").docListItem()

        DocLink(title: "UP-030", destination: "doc:tarwin/decisions/up/up-030-the-system-call-table-a-train-records-29-700c139c").docListItem()

        DocLink(title: "UP-031", destination: "doc:tarwin/decisions/up/up-031-the-kernel-digest-of-a-train-manifest-and-65221e1b").docListItem()

        DocLink(title: "UP-032", destination: "doc:tarwin/decisions/up/up-032-recovery-s-reinstallation-of-a-slot-6-5-833d0f6a").docListItem()

        DocLink(title: "UP-033", destination: "doc:tarwin/decisions/up/up-033-the-soft-reboot-probe-reboots-into-a-train-e610bebc").docListItem()

        DocLink(title: "UP-034", destination: "doc:tarwin/decisions/up/up-034-soft-reboot-runs-on-the-hosted-machine-through-f8db06c7").docListItem()

        DocLink(title: "UP-035", destination: "doc:tarwin/decisions/up/up-035-a-train-may-be-installed-over-one-that-aa50f5b9").docListItem()

        DocLink(title: "UP-036", destination: "doc:tarwin/decisions/up/up-036-recovery-obtains-the-train-it-reinstalls-or-repairs-3545a95e").docListItem()

        DocLink(title: "UP-037", destination: "doc:tarwin/decisions/up/up-037-runningsystemcalltable-is-generated-in-every-build-of-694b28a6").docListItem()

        DocLink(title: "UP-038", destination: "doc:tarwin/decisions/up/up-038-a-train-s-manifest-is-signed-only-with-48c0be6b").docListItem()

        DocLink(title: "UP-039", destination: "doc:tarwin/decisions/up/up-039-the-trains-whose-boot-information-blocks-the-kernel-05172fcd").docListItem()

        DocLink(title: "UP-040", destination: "doc:tarwin/decisions/up/up-040-a-train-published-by-a-server-is-downloaded-47c4fd81").docListItem()

        DocLink(title: "UP-041", destination: "doc:tarwin/decisions/up/up-041-29-3-step-3-s-devicekit-quiesces-every-8e62fcc0").docListItem()

        DocLink(title: "UP-042", destination: "doc:tarwin/decisions/up/up-042-the-required-drivers-a-train-is-verified-against-4f932a8b").docListItem()

        DocLink(title: "UP-043", destination: "doc:tarwin/decisions/up/up-043-a-train-is-asked-for-by-the-root-d2b93dc2").docListItem()

        DocLink(title: "UP-044", destination: "doc:tarwin/decisions/up/up-044-29-3-step-3-s-the-kernel-stops-2d1de46a").docListItem()

        DocLink(title: "UP-045", destination: "doc:tarwin/decisions/up/up-045-what-the-kernel-entered-by-a-soft-reboot-e9cd3af0").docListItem()

        DocLink(title: "UP-046", destination: "doc:tarwin/decisions/up/up-046-the-platform-of-a-live-activation-29-2-a2e96202").docListItem()

        DocLink(title: "UP-047", destination: "doc:tarwin/decisions/up/up-047-a-soft-reboot-has-no-tarboot-so-the-cc090902").docListItem()

        DocLink(title: "UP-048", destination: "doc:tarwin/decisions/up/up-048-a-soft-reboot-that-fails-in-step-3-b5824a27").docListItem()

        DocLink(title: "UP-049", destination: "doc:tarwin/decisions/up/up-049-the-soft-reboot-sequence-itself-holds-the-next-af6685da").docListItem()

        DocLink(title: "UP-050", destination: "doc:tarwin/decisions/up/up-050-one-function-acts-on-what-an-installation-and-bd0c40c5").docListItem()

        DocLink(title: "UP-051", destination: "doc:tarwin/decisions/up/up-051-a-download-continues-after-the-update-service-restarted-e7e8f863").docListItem()

        DocLink(title: "UP-052", destination: "doc:tarwin/decisions/up/up-052-a-release-publishes-a-train-with-publishtrain-sources-d94443f3").docListItem()

        DocLink(title: "UP-053", destination: "doc:tarwin/decisions/up/up-053-the-update-service-s-round-is-one-operation-e5293883").docListItem()

        DocLink(title: "UP-054", destination: "doc:tarwin/decisions/up/up-054-a-download-s-backing-is-a-journaledtraindownloadstore-over-b42fd7d2").docListItem()

        DocLink(title: "UP-055", destination: "doc:tarwin/decisions/up/up-055-check-embedded-sh-is-the-package-s-own-8406c72c").docListItem()

        DocLink(title: "UP-057", destination: "doc:tarwin/decisions/up/up-057-a-publication-written-over-another-first-withdraws-every-0058741c").docListItem()

        DocLink(title: "UP-058", destination: "doc:tarwin/decisions/up/up-058-livesnapshots-holds-one-system-image-root-in-at-bd31a3ab").docListItem()

        DocLink(title: "UP-060", destination: "doc:tarwin/decisions/up/up-060-livesystemimages-has-livesnapshots-capacity-1-mount-slots-250a2d85").docListItem()

        DocLink(title: "UP-061", destination: "doc:tarwin/decisions/up/up-061-newestchangelogtrain-uses-33-6-s-single-ordering-when-d3f5c421").docListItem()

        DocLink(title: "UP-062", destination: "doc:tarwin/decisions/up/up-062-the-update-service-s-download-backing-over-storage-523e03f3").docListItem()

        DocLink(title: "UP-063", destination: "doc:tarwin/decisions/up/up-063-platformtrainauthority-now-applies-the-signer-dependent-ceeb67e8").docListItem()

        DocLink(title: "UP-064", destination: "doc:tarwin/decisions/up/up-064-a-hypervisor-declaration-s-availability-lifecycle-is-3b08ee79").docListItem()

        DocLink(title: "UP-065", destination: "doc:tarwin/decisions/up/up-065-the-system-service-restart-mechanism-is-19758a6b").docListItem()

        DocLink(title: "UP-066", destination: "doc:tarwin/decisions/up/up-066-a-download-store-also-restores-staged-bytes-d805d56b").docListItem()

        DocLink(title: "UP-059", destination: "doc:tarwin/decisions/up/up-059-live-activation-does-not-require-the-running-train-f64e1196").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
