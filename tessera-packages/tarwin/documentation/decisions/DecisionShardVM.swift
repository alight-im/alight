import DocKit

/// Navigation for the `VM` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "VM decision shard", path: "tarwin/decisions/shards/vm")
enum DecisionShardVM {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("VM decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 79 Tarwin implementation decision pages whose identifier prefix is VM.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "VM-080", destination: "doc:tarwin/decisions/vm/vm-080-kvm-vcpu-handle-close-is-exact-ownership-across-0cb5a443").docListItem()

        DocLink(title: "VM-079", destination: "doc:tarwin/decisions/vm/vm-079-virtio-net-segmentation-offload-negotiation-is-family-and-38fd456f").docListItem()

        DocLink(title: "VM-078", destination: "doc:tarwin/decisions/vm/vm-078-live-migration-source-and-destination-sessions-compose-the-4206d287").docListItem()

        DocLink(title: "VM-071", destination: "doc:tarwin/decisions/vm/vm-071-tvmm-s-rv64-machine-answers-vs-mode-ecall-70e5c72a").docListItem()

        DocLink(title: "VM-072", destination: "doc:tarwin/decisions/vm/vm-072-the-kvm-hosted-machine-s-virtio-rtc-composes-ea3ce9a6").docListItem()

        DocLink(title: "VM-073", destination: "doc:tarwin/decisions/vm/vm-073-migration-byte-stream-reception-is-split-into-bounded-30b43c4a").docListItem()

        DocLink(title: "VM-074", destination: "doc:tarwin/decisions/vm/vm-074-a-migration-state-stream-is-retransmitted-by-object-200f6468").docListItem()

        DocLink(title: "VM-075", destination: "doc:tarwin/decisions/vm/vm-075-a-live-migration-source-transfer-composes-iterative-memory-2c2e65d2").docListItem()

        DocLink(title: "VM-076", destination: "doc:tarwin/decisions/vm/vm-076-one-confidential-migration-byte-stream-may-carry-both-71c832fe").docListItem()

        DocLink(title: "VM-001", destination: "doc:tarwin/decisions/vm/vm-001-negotiate-only-implemented-features-on-split-queues-b524cbad").docListItem()

        DocLink(title: "VM-002", destination: "doc:tarwin/decisions/vm/vm-002-bind-a-migration-to-an-epoch-freeze-cpus-ea61f961").docListItem()

        DocLink(title: "VM-003", destination: "doc:tarwin/decisions/vm/vm-003-bind-android-surface-routing-and-service-grants-to-bd4b6890").docListItem()

        DocLink(title: "VM-004", destination: "doc:tarwin/decisions/vm/vm-004-keep-ember-as-the-graphics-api-and-the-11dc53a9").docListItem()

        DocLink(title: "VM-016", destination: "doc:tarwin/decisions/vm/vm-016-virtio-vsock-pci-carries-stream-and-negotiated-seqpacket-2ab41a42").docListItem()

        DocLink(title: "VM-017", destination: "doc:tarwin/decisions/vm/vm-017-tvmm-composes-a-direct-tarwin-boot-handoff-only-b18c5d34").docListItem()

        DocLink(title: "VM-018", destination: "doc:tarwin/decisions/vm/vm-018-firmware-flattened-device-trees-are-encoded-from-typed-640f39db").docListItem()

        DocLink(title: "VM-019", destination: "doc:tarwin/decisions/vm/vm-019-tvmm-cpu-topology-is-rectangular-thread-varies-fastest-532def05").docListItem()

        DocLink(title: "VM-020", destination: "doc:tarwin/decisions/vm/vm-020-a-virtio-fs-dax-window-is-an-explicit-fc24f7d6").docListItem()

        DocLink(title: "VM-005", destination: "doc:tarwin/decisions/vm/vm-005-tvmm-cpu-hot-plug-is-a-serialized-ownership-b3c26bac").docListItem()

        DocLink(title: "VM-006", destination: "doc:tarwin/decisions/vm/vm-006-tvmm-pci-hot-removal-hides-the-slot-from-c66bda03").docListItem()

        DocLink(title: "VM-007", destination: "doc:tarwin/decisions/vm/vm-007-tvmm-represents-firmware-hot-plug-notification-as-a-1c4021cd").docListItem()

        DocLink(title: "VM-008", destination: "doc:tarwin/decisions/vm/vm-008-virtio-rng-is-backed-only-by-the-vm-59842c30").docListItem()

        DocLink(title: "VM-009", destination: "doc:tarwin/decisions/vm/vm-009-tvmm-virtio-input-exposes-one-serialized-136-byte-3f481580").docListItem()

        DocLink(title: "VM-010", destination: "doc:tarwin/decisions/vm/vm-010-tvmm-virtio-pmem-uses-the-non-shared-memory-ad67210b").docListItem()

        DocLink(title: "VM-011", destination: "doc:tarwin/decisions/vm/vm-011-tvmm-virtio-balloon-offers-must-tell-host-deflate-a3f7be68").docListItem()

        DocLink(title: "VM-012", destination: "doc:tarwin/decisions/vm/vm-012-tvmm-virtio-blk-exposes-at-most-64-request-19403eeb").docListItem()

        DocLink(title: "VM-013", destination: "doc:tarwin/decisions/vm/vm-013-tvmm-virtio-net-exposes-at-most-64-fixed-675ec449").docListItem()

        DocLink(title: "VM-014", destination: "doc:tarwin/decisions/vm/vm-014-tvmm-virtio-sound-exposes-at-most-64-fixed-45af095a").docListItem()

        DocLink(title: "VM-015", destination: "doc:tarwin/decisions/vm/vm-015-tvmm-virtio-fs-currently-implements-the-transport-boundary-8fb3b278").docListItem()

        DocLink(title: "VM-021", destination: "doc:tarwin/decisions/vm/vm-021-tvmm-virtio-gpu-exposes-the-non-vga-2d-74ff7829").docListItem()

        DocLink(title: "VM-022", destination: "doc:tarwin/decisions/vm/vm-022-tvmm-virtio-iommu-exposes-the-modern-pci-request-782c8c65").docListItem()

        DocLink(title: "VM-023", destination: "doc:tarwin/decisions/vm/vm-023-tvmm-implements-a-bounded-measured-boot-tpm-profile-9fbb1a22").docListItem()

        DocLink(title: "VM-024", destination: "doc:tarwin/decisions/vm/vm-024-tvmm-migration-memory-frames-use-the-private-canonical-8c09197c").docListItem()

        DocLink(title: "VM-025", destination: "doc:tarwin/decisions/vm/vm-025-the-initial-live-migration-memory-image-is-emitted-8bf7f70c").docListItem()

        DocLink(title: "VM-026", destination: "doc:tarwin/decisions/vm/vm-026-tvmm-s-aarch64-cpu-power-control-implements-exactly-943eca03").docListItem()

        DocLink(title: "VM-027", destination: "doc:tarwin/decisions/vm/vm-027-android-window-bridge-input-payloads-are-canonical-b7a448f2").docListItem()

        DocLink(title: "VM-028", destination: "doc:tarwin/decisions/vm/vm-028-tvmm-s-aarch64-machine-firmware-is-composed-as-07e8a8cc").docListItem()

        DocLink(title: "VM-029", destination: "doc:tarwin/decisions/vm/vm-029-tvmm-s-ptp-precise-time-device-is-the-d92c9790").docListItem()

        DocLink(title: "VM-030", destination: "doc:tarwin/decisions/vm/vm-030-tvmm-migration-cpu-device-state-uses-a-separate-bc2862f3").docListItem()

        DocLink(title: "VM-031", destination: "doc:tarwin/decisions/vm/vm-031-tvmm-s-machine-runtime-is-the-single-serialized-f10842e3").docListItem()

        DocLink(title: "VM-032", destination: "doc:tarwin/decisions/vm/vm-032-tvmm-direct-boot-installation-consumes-only-already-83364602").docListItem()

        DocLink(title: "VM-033", destination: "doc:tarwin/decisions/vm/vm-033-tvmm-migration-memory-and-stopped-state-frames-travel-a81cdf99").docListItem()

        DocLink(title: "VM-034", destination: "doc:tarwin/decisions/vm/vm-034-the-authenticated-migration-transport-is-composition-not-4e0fba1e").docListItem()

        DocLink(title: "VM-035", destination: "doc:tarwin/decisions/vm/vm-035-an-x64-direct-boot-enters-through-an-environment-06748206").docListItem()

        DocLink(title: "VM-036", destination: "doc:tarwin/decisions/vm/vm-036-tvmm-reaches-the-23-3-calls-through-tvmmnativehypervisor-90debde5").docListItem()

        DocLink(title: "VM-037", destination: "doc:tarwin/decisions/vm/vm-037-a-machine-on-the-native-hypervisor-is-owned-dc3f62d3").docListItem()

        DocLink(title: "VM-038", destination: "doc:tarwin/decisions/vm/vm-038-an-x64-machine-is-described-to-a-non-6546f894").docListItem()

        DocLink(title: "VM-039", destination: "doc:tarwin/decisions/vm/vm-039-a-linux-x86-64-kernel-is-entered-directly-750d8928").docListItem()

        DocLink(title: "VM-040", destination: "doc:tarwin/decisions/vm/vm-040-on-a-linux-x86-64-host-tvmm-run-c6c76668").docListItem()

        DocLink(title: "VM-041", destination: "doc:tarwin/decisions/vm/vm-041-the-kvm-hosted-linux-machine-tvmm-sources-tvmmlinux-e9699d4a").docListItem()

        DocLink(title: "VM-042", destination: "doc:tarwin/decisions/vm/vm-042-an-x64-machine-s-vcpus-other-than-the-3d5685b2").docListItem()

        DocLink(title: "VM-043", destination: "doc:tarwin/decisions/vm/vm-043-tvmm-s-linux-host-stack-is-generic-over-d99fddb4").docListItem()

        DocLink(title: "VM-044", destination: "doc:tarwin/decisions/vm/vm-044-a-24-4-snapshot-is-three-files-in-45a0db78").docListItem()

        DocLink(title: "VM-045", destination: "doc:tarwin/decisions/vm/vm-045-a-tessera-guest-on-the-kvm-host-backend-169922a0").docListItem()

        DocLink(title: "VM-046", destination: "doc:tarwin/decisions/vm/vm-046-the-kvm-hosted-machine-vm-041-takes-and-4c37dde2").docListItem()

        DocLink(title: "VM-047", destination: "doc:tarwin/decisions/vm/vm-047-a-snapshot-of-a-machine-24-4-holds-cf129394").docListItem()

        DocLink(title: "VM-048", destination: "doc:tarwin/decisions/vm/vm-048-nat-by-default-24-3-on-a-host-9c46f636").docListItem()

        DocLink(title: "VM-049", destination: "doc:tarwin/decisions/vm/vm-049-multi-queue-for-virtio-net-24-3-needs-107879f0").docListItem()

        DocLink(title: "VM-050", destination: "doc:tarwin/decisions/vm/vm-050-section-24-3-lists-virtio-rng-among-the-6738c10c").docListItem()

        DocLink(title: "VM-051", destination: "doc:tarwin/decisions/vm/vm-051-section-24-3-requires-virtio-blk-with-multi-7874de32").docListItem()

        DocLink(title: "VM-052", destination: "doc:tarwin/decisions/vm/vm-052-section-24-2-says-of-cpus-up-to-8862df56").docListItem()

        DocLink(title: "VM-053", destination: "doc:tarwin/decisions/vm/vm-053-section-24-2-says-of-memory-guest-ram-f03ccadd").docListItem()

        DocLink(title: "VM-054", destination: "doc:tarwin/decisions/vm/vm-054-section-24-3-lists-virtio-vsock-stream-and-fc07519c").docListItem()

        DocLink(title: "VM-055", destination: "doc:tarwin/decisions/vm/vm-055-section-24-2-says-guest-ram-is-memory-7cb0b0ba").docListItem()

        DocLink(title: "VM-056", destination: "doc:tarwin/decisions/vm/vm-056-section-24-3-lists-virtio-vsock-stream-and-fd13ae25").docListItem()

        DocLink(title: "VM-057", destination: "doc:tarwin/decisions/vm/vm-057-section-24-3-lists-virtio-net-with-offloads-b118074d").docListItem()

        DocLink(title: "VM-058", destination: "doc:tarwin/decisions/vm/vm-058-section-24-3-lists-virtio-fs-for-host-aad18874").docListItem()

        DocLink(title: "VM-059", destination: "doc:tarwin/decisions/vm/vm-059-section-24-3-s-socket-device-offers-connections-221e5a84").docListItem()

        DocLink(title: "VM-060", destination: "doc:tarwin/decisions/vm/vm-060-section-24-3-gives-virtio-fs-dax-windows-994f07f2").docListItem()

        DocLink(title: "VM-061", destination: "doc:tarwin/decisions/vm/vm-061-section-24-2-gives-every-guest-a-virtual-78a2f800").docListItem()

        DocLink(title: "VM-062", destination: "doc:tarwin/decisions/vm/vm-062-section-24-3-lists-virtio-input-keyboard-pointer-0b1bed52").docListItem()

        DocLink(title: "VM-063", destination: "doc:tarwin/decisions/vm/vm-063-section-24-4-lists-device-and-cpu-hot-a20cdc81").docListItem()

        DocLink(title: "VM-066", destination: "doc:tarwin/decisions/vm/vm-066-a-virtio-pmem-device-has-a-stopped-state-16539fab").docListItem()

        DocLink(title: "VM-067", destination: "doc:tarwin/decisions/vm/vm-067-a-virtio-sound-device-has-a-stopped-state-03a49f0e").docListItem()

        DocLink(title: "VM-068", destination: "doc:tarwin/decisions/vm/vm-068-tvmm-run-pmem-path-mib-gives-the-kvm-692cdc12").docListItem()

        DocLink(title: "VM-069", destination: "doc:tarwin/decisions/vm/vm-069-a-snapshot-of-a-machine-with-virtio-pmem-ee7c7dfb").docListItem()

        DocLink(title: "VM-070", destination: "doc:tarwin/decisions/vm/vm-070-an-alarm-capable-virtio-rtc-device-records-after-de90dc48").docListItem()

        DocLink(title: "VM-065", destination: "doc:tarwin/decisions/vm/vm-065-the-kvm-hosted-x64-machine-has-its-precise-0e5eaecc").docListItem()

        DocLink(title: "VM-077", destination: "doc:tarwin/decisions/vm/vm-077-direct-boot-tvmm-machines-publish-their-measurements-as-e856bf37").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
