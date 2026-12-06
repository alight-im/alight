import DocKit

/// Navigation for the `FZ` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "FZ decision shard", path: "tarwin/decisions/shards/fz")
enum DecisionShardFZ {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("FZ decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 47 Tarwin implementation decision pages whose identifier prefix is FZ.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "FZ-001", destination: "doc:tarwin/decisions/fz/fz-001-the-negative-input-harnesses-live-in-one-package-9404ce0c").docListItem()

        DocLink(title: "FZ-002", destination: "doc:tarwin/decisions/fz/fz-002-coverage-is-behavioral-each-execution-reports-the-classes-4ce6b9ff").docListItem()

        DocLink(title: "FZ-003", destination: "doc:tarwin/decisions/fz/fz-003-a-run-is-a-pure-function-of-its-49162c5e").docListItem()

        DocLink(title: "FZ-004", destination: "doc:tarwin/decisions/fz/fz-004-each-target-emits-the-existing-tarwin-fuzz-health-7f65b086").docListItem()

        DocLink(title: "FZ-005", destination: "doc:tarwin/decisions/fz/fz-005-the-system-call-entry-oracle-treats-a-call-b7ef8021").docListItem()

        DocLink(title: "FZ-006", destination: "doc:tarwin/decisions/fz/fz-006-the-file-system-harness-checks-a-digest-pinned-7c4045b5").docListItem()

        DocLink(title: "FZ-007", destination: "doc:tarwin/decisions/fz/fz-007-the-packet-harness-recomputes-internet-checksums-header-2e9319f4").docListItem()

        DocLink(title: "FZ-008", destination: "doc:tarwin/decisions/fz/fz-008-the-hypervisor-harness-reads-section-23-3-with-e6193bf1").docListItem()

        DocLink(title: "FZ-009", destination: "doc:tarwin/decisions/fz/fz-009-the-ring-harness-plays-the-hostile-side-of-6ac1f7b6").docListItem()

        DocLink(title: "FZ-010", destination: "doc:tarwin/decisions/fz/fz-010-the-hardening-harness-judges-a-page-table-word-f8c092ad").docListItem()

        DocLink(title: "FZ-011", destination: "doc:tarwin/decisions/fz/fz-011-the-panic-harness-requires-of-an-accepted-firmware-6c7e7393").docListItem()

        DocLink(title: "FZ-012", destination: "doc:tarwin/decisions/fz/fz-012-the-probe-harness-reads-section-27-as-follows-788b2d61").docListItem()

        DocLink(title: "FZ-013", destination: "doc:tarwin/decisions/fz/fz-013-the-probe-verifier-harness-judges-each-term-of-7721877d").docListItem()

        DocLink(title: "FZ-014", destination: "doc:tarwin/decisions/fz/fz-014-the-boot-harness-holds-a-reader-of-the-53034d94").docListItem()

        DocLink(title: "FZ-015", destination: "doc:tarwin/decisions/fz/fz-015-the-update-harness-judges-tarwin-update-with-its-9a9dd04e").docListItem()

        DocLink(title: "FZ-016", destination: "doc:tarwin/decisions/fz/fz-016-the-intel-run-path-harness-vmx-guest-judges-aca69a91").docListItem()

        DocLink(title: "FZ-017", destination: "doc:tarwin/decisions/fz/fz-017-the-engine-keeps-a-counterexample-past-its-cap-f3f374ae").docListItem()

        DocLink(title: "FZ-018", destination: "doc:tarwin/decisions/fz/fz-018-the-acpi-harness-acpi-judges-acpiinterpreter-with-an-b240cfb8").docListItem()

        DocLink(title: "FZ-019", destination: "doc:tarwin/decisions/fz/fz-019-the-pci-harness-pci-config-gives-probepcifunction-a-5add6c06").docListItem()

        DocLink(title: "FZ-020", destination: "doc:tarwin/decisions/fz/fz-020-the-hid-harnesses-hid-input-ring-judge-hidinput-cd65a912").docListItem()

        DocLink(title: "FZ-021", destination: "doc:tarwin/decisions/fz/fz-021-the-virtio-harness-virtio-guest-plays-the-device-8958073e").docListItem()

        DocLink(title: "FZ-022", destination: "doc:tarwin/decisions/fz/fz-022-the-usb-harnesses-usb-descriptors-usb-net-blocks-c06492f1").docListItem()

        DocLink(title: "FZ-023", destination: "doc:tarwin/decisions/fz/fz-023-the-nvme-harness-nvme-controller-plays-the-controller-97f6dd2e").docListItem()

        DocLink(title: "FZ-024", destination: "doc:tarwin/decisions/fz/fz-024-the-tvmm-harness-tvmm-block-plays-the-guest-3f7632b7").docListItem()

        DocLink(title: "FZ-025", destination: "doc:tarwin/decisions/fz/fz-025-the-nat-harness-tvmm-nat-plays-both-sides-4f5b954f").docListItem()

        DocLink(title: "FZ-026", destination: "doc:tarwin/decisions/fz/fz-026-the-migration-harness-tvmm-migration-is-the-hostile-805ccf79").docListItem()

        DocLink(title: "FZ-027", destination: "doc:tarwin/decisions/fz/fz-027-the-tvmm-fs-target-plays-the-guest-of-29e0c598").docListItem()

        DocLink(title: "FZ-028", destination: "doc:tarwin/decisions/fz/fz-028-the-tvmm-vsock-target-drives-tvmmvsockswitch-from-both-6dd29f4b").docListItem()

        DocLink(title: "FZ-029", destination: "doc:tarwin/decisions/fz/fz-029-the-tvmm-iommu-target-plays-the-guest-of-cdae2bb1").docListItem()

        DocLink(title: "FZ-030", destination: "doc:tarwin/decisions/fz/fz-030-the-gpu-memory-target-drives-tarwin-gpu-s-f17544fc").docListItem()

        DocLink(title: "FZ-031", destination: "doc:tarwin/decisions/fz/fz-031-the-tvmm-tpm-target-judges-virtualtpm-and-virtualtpmfifo-5dee6300").docListItem()

        DocLink(title: "FZ-032", destination: "doc:tarwin/decisions/fz/fz-032-the-hardening-target-s-policy-input-compares-the-341a4831").docListItem()

        DocLink(title: "FZ-033", destination: "doc:tarwin/decisions/fz/fz-033-the-hardening-target-s-cpu-table-input-encodes-07369103").docListItem()

        DocLink(title: "FZ-035", destination: "doc:tarwin/decisions/fz/fz-035-the-gpu-doorbells-target-judges-the-doorbell-decision-aa68ef14").docListItem()

        DocLink(title: "FZ-034", destination: "doc:tarwin/decisions/fz/fz-034-the-power-wakelocks-target-fuzzes-one-wakelocks-table-eb9c9cd0").docListItem()

        DocLink(title: "FZ-036", destination: "doc:tarwin/decisions/fz/fz-036-the-gpu-queues-target-compares-tvgpuspscring-with-an-e3bda977").docListItem()

        DocLink(title: "FZ-037", destination: "doc:tarwin/decisions/fz/fz-037-the-object-handles-target-fuzzes-handleslot-as-a-16947bd7").docListItem()

        DocLink(title: "FZ-038", destination: "doc:tarwin/decisions/fz/fz-038-the-image-paging-target-uses-the-blake3-reference-e57f866c").docListItem()

        DocLink(title: "FZ-039", destination: "doc:tarwin/decisions/fz/fz-039-the-svm-exit-target-treats-amd-vmexit-classification-1d9270c4").docListItem()

        DocLink(title: "FZ-040", destination: "doc:tarwin/decisions/fz/fz-040-the-system-exit-target-treats-aarch64-esr-syndromes-e694bed6").docListItem()

        DocLink(title: "FZ-041", destination: "doc:tarwin/decisions/fz/fz-041-the-dirty-bitmap-target-treats-dirty-log-geometry-1ab4f3f1").docListItem()

        DocLink(title: "FZ-042", destination: "doc:tarwin/decisions/fz/fz-042-the-net-filter-target-treats-packet-filter-and-6a79acb6").docListItem()

        DocLink(title: "FZ-043", destination: "doc:tarwin/decisions/fz/fz-043-the-net-filter-chain-target-treats-hook-token-743c7093").docListItem()

        DocLink(title: "FZ-044", destination: "doc:tarwin/decisions/fz/fz-044-the-endpoint-create-target-invokes-the-public-endpoint-29f5ce9e").docListItem()

        DocLink(title: "FZ-045", destination: "doc:tarwin/decisions/fz/fz-045-the-sync-wait-address-target-drives-the-physical-f7b05c77").docListItem()

        DocLink(title: "FZ-046", destination: "doc:tarwin/decisions/fz/fz-046-the-trfs-journal-target-treats-trfs-publication-as-f35cca55").docListItem()

        DocLink(title: "FZ-047", destination: "doc:tarwin/decisions/fz/fz-047-the-syscall-dispatch-target-drives-dispatchcall-directly-55d8b287").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
