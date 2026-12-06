import DocKit

/// Navigation for the `DV` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "DV decision shard", path: "tarwin/decisions/shards/dv")
enum DecisionShardDV {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("DV decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 162 Tarwin implementation decision pages whose identifier prefix is DV.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "DV-166", destination: "doc:tarwin/decisions/dv/dv-166-devicekithotplugreconciliation-closes-one-whole-hot-plug-dd343ed7").docListItem()

        DocLink(title: "DV-167", destination: "doc:tarwin/decisions/dv/dv-167-a-ps-2-keyboard-input-report-carries-three-34095740").docListItem()

        DocLink(title: "DV-165", destination: "doc:tarwin/decisions/dv/dv-165-hot-unplug-commitment-is-exact-across-the-asynchronous-e8b63c5f").docListItem()

        DocLink(title: "DV-164", destination: "doc:tarwin/decisions/dv/dv-164-devicekitmanagerruntime-keeps-exact-nonzero-outstanding-a80498e4").docListItem()

        DocLink(title: "DV-163", destination: "doc:tarwin/decisions/dv/dv-163-hardwareremovalbatchexecution-supplies-the-interleaving-d4b3c3e4").docListItem()

        DocLink(title: "DV-162", destination: "doc:tarwin/decisions/dv/dv-162-hardwareremovalexecution-serializes-the-driver-calls-of-76c052e3").docListItem()

        DocLink(title: "DV-160", destination: "doc:tarwin/decisions/dv/dv-160-machineinventory-pcipowerfacts-publishes-validated-pci-7c3460ce").docListItem()

        DocLink(title: "DV-159", destination: "doc:tarwin/decisions/dv/dv-159-an-scmi-pin-control-description-is-the-direct-d2e68b43").docListItem()

        DocLink(title: "DV-158", destination: "doc:tarwin/decisions/dv/dv-158-probepcifunction-retains-the-exact-function-level-reset-9e67c971").docListItem()

        DocLink(title: "DV-153", destination: "doc:tarwin/decisions/dv/dv-153-acpi-ivrs-pci-enumeration-composes-amd-iommu-coverage-82bd7122").docListItem()

        DocLink(title: "DV-152", destination: "doc:tarwin/decisions/dv/dv-152-acpi-dmar-pci-enumeration-composes-x64-legacy-vt-915441c9").docListItem()

        DocLink(title: "DV-151", destination: "doc:tarwin/decisions/dv/dv-151-acpi-iort-pci-enumeration-composes-iommu-translation-4206fd9e").docListItem()

        DocLink(title: "DV-150", destination: "doc:tarwin/decisions/dv/dv-150-device-tree-pci-host-enumeration-composes-iommu-51bd0939").docListItem()

        DocLink(title: "DV-149", destination: "doc:tarwin/decisions/dv/dv-149-device-tree-iommu-stream-identifier-resolution-is-bounded-010efaef").docListItem()

        DocLink(title: "DV-001", destination: "doc:tarwin/decisions/dv/dv-001-for-19-6-restart-teardown-preserve-outstanding-data-9da6fd52").docListItem()

        DocLink(title: "DV-002", destination: "doc:tarwin/decisions/dv/dv-002-deviceslot-setpowerstate-uses-pci-numbering-on-the-private-3ad44558").docListItem()

        DocLink(title: "DV-003", destination: "doc:tarwin/decisions/dv/dv-003-the-devicekit-manager-registry-keeps-stable-128-bit-83054f92").docListItem()

        DocLink(title: "DV-004", destination: "doc:tarwin/decisions/dv/dv-004-represent-the-device-diagnostics-of-tarwin-35-inside-f932ba62").docListItem()

        DocLink(title: "DV-005", destination: "doc:tarwin/decisions/dv/dv-005-peer-to-peer-dma-consent-is-an-exact-1ae02261").docListItem()

        DocLink(title: "DV-006", destination: "doc:tarwin/decisions/dv/dv-006-match-specificity-devicekit-6-2-rule-1-compares-daec01cc").docListItem()

        DocLink(title: "DV-007", destination: "doc:tarwin/decisions/dv/dv-007-scoring-rule-3-s-driver-of-the-device-ae8225e6").docListItem()

        DocLink(title: "DV-008", destination: "doc:tarwin/decisions/dv/dv-008-a-registryquery-matches-a-node-when-the-node-d006e0a3").docListItem()

        DocLink(title: "DV-009", destination: "doc:tarwin/decisions/dv/dv-009-prefergeneric-is-applied-by-a-stable-partition-after-c84cd852").docListItem()

        DocLink(title: "DV-010", destination: "doc:tarwin/decisions/dv/dv-010-after-a-restart-budget-is-exhausted-trying-the-fcdaade9").docListItem()

        DocLink(title: "DV-011", destination: "doc:tarwin/decisions/dv/dv-011-deviceslot-mmioranges-returns-handles-through-a-user-0a1e7be1").docListItem()

        DocLink(title: "DV-012", destination: "doc:tarwin/decisions/dv/dv-012-runtime-power-assertions-carry-the-greatest-resume-latency-a776dcba").docListItem()

        DocLink(title: "DV-013", destination: "doc:tarwin/decisions/dv/dv-013-dmabuffer-create-requires-the-memory-range-s-offset-a4334c4e").docListItem()

        DocLink(title: "DV-014", destination: "doc:tarwin/decisions/dv/dv-014-driver-update-offers-collapse-to-the-latest-installed-bb5d35f0").docListItem()

        DocLink(title: "DV-015", destination: "doc:tarwin/decisions/dv/dv-015-deviceslot-interrupts-uses-the-same-user-uint64-array-c1319658").docListItem()

        DocLink(title: "DV-016", destination: "doc:tarwin/decisions/dv/dv-016-deviceslot-firmwarecall-slot-service-input-inputcount-bc6770a9").docListItem()

        DocLink(title: "DV-017", destination: "doc:tarwin/decisions/dv/dv-017-shared-virtual-addressing-binds-one-pasid-per-process-fafe0619").docListItem()

        DocLink(title: "DV-018", destination: "doc:tarwin/decisions/dv/dv-018-device-tree-platform-inventory-consists-of-enabled-non-2e4f0a2c").docListItem()

        DocLink(title: "DV-019", destination: "doc:tarwin/decisions/dv/dv-019-family-endpoint-authority-is-evaluated-only-against-bb216c04").docListItem()

        DocLink(title: "DV-020", destination: "doc:tarwin/decisions/dv/dv-020-orderly-provider-plane-removal-is-two-leaf-to-a4efce87").docListItem()

        DocLink(title: "DV-021", destination: "doc:tarwin/decisions/dv/dv-021-driver-package-validation-rejects-empty-or-duplicate-68f5c922").docListItem()

        DocLink(title: "DV-022", destination: "doc:tarwin/decisions/dv/dv-022-application-registry-projection-shows-only-family-names-78f18615").docListItem()

        DocLink(title: "DV-023", destination: "doc:tarwin/decisions/dv/dv-023-a-shared-model-driver-process-is-keyed-only-0429c17c").docListItem()

        DocLink(title: "DV-024", destination: "doc:tarwin/decisions/dv/dv-024-system-sleep-uses-the-power-dependency-plane-rather-d3c98d65").docListItem()

        DocLink(title: "DV-025", destination: "doc:tarwin/decisions/dv/dv-025-a-drivercontext-firmware-name-request-names-the-exact-0cf884a9").docListItem()

        DocLink(title: "DV-026", destination: "doc:tarwin/decisions/dv/dv-026-dependencykind-is-exactly-the-four-power-plane-resources-5bb89db9").docListItem()

        DocLink(title: "DV-027", destination: "doc:tarwin/decisions/dv/dv-027-operating-point-selection-caps-at-the-lower-of-d00b1253").docListItem()

        DocLink(title: "DV-028", destination: "doc:tarwin/decisions/dv/dv-028-the-network-families-of-the-9-3-userinitiated-0ffc1ae5").docListItem()

        DocLink(title: "DV-029", destination: "doc:tarwin/decisions/dv/dv-029-pcie-tunnel-device-identity-is-the-opaque-exact-1c52432b").docListItem()

        DocLink(title: "DV-030", destination: "doc:tarwin/decisions/dv/dv-030-developer-mode-device-recording-is-one-exact-lease-b859687d").docListItem()

        DocLink(title: "DV-031", destination: "doc:tarwin/decisions/dv/dv-031-devicekit-manager-logging-is-a-typed-structured-event-e8cd3ed2").docListItem()

        DocLink(title: "DV-032", destination: "doc:tarwin/decisions/dv/dv-032-a-driver-sandbox-inventory-is-exact-and-closed-84d42da5").docListItem()

        DocLink(title: "DV-033", destination: "doc:tarwin/decisions/dv/dv-033-the-swift-core-driver-interface-represents-slot-memory-7458d206").docListItem()

        DocLink(title: "DV-034", destination: "doc:tarwin/decisions/dv/dv-034-family-endpoint-registration-is-valid-only-for-a-ddd04a85").docListItem()

        DocLink(title: "DV-035", destination: "doc:tarwin/decisions/dv/dv-035-powercontrol-s-swift-surface-has-separate-enable-and-0a08d899").docListItem()

        DocLink(title: "DV-036", destination: "doc:tarwin/decisions/dv/dv-036-mmio-ordering-in-the-swift-register-interface-is-3bc3d28d").docListItem()

        DocLink(title: "DV-037", destination: "doc:tarwin/decisions/dv/dv-037-pcie-configspace-accepts-byte-word-and-double-word-e93904ef").docListItem()

        DocLink(title: "DV-038", destination: "doc:tarwin/decisions/dv/dv-038-dma-alignment-and-boundary-constraints-are-nonzero-powers-be8563a5").docListItem()

        DocLink(title: "DV-039", destination: "doc:tarwin/decisions/dv/dv-039-interruptsource-pairs-one-port-notification-with-one-42353a70").docListItem()

        DocLink(title: "DV-040", destination: "doc:tarwin/decisions/dv/dv-040-the-hosted-swift-volatile-mmio-backend-uses-the-40e7866e").docListItem()

        DocLink(title: "DV-041", destination: "doc:tarwin/decisions/dv/dv-041-virtio-input-configuration-reads-are-serialized-select-41750623").docListItem()

        DocLink(title: "DV-042", destination: "doc:tarwin/decisions/dv/dv-042-the-driver-api-catalog-is-an-explicit-closed-9bfd6a95").docListItem()

        DocLink(title: "DV-043", destination: "doc:tarwin/decisions/dv/dv-043-message-signaled-interrupt-enumeration-validates-the-77f9a0f7").docListItem()

        DocLink(title: "DV-044", destination: "doc:tarwin/decisions/dv/dv-044-msi-x-table-programming-is-a-serialized-masked-ad2551b4").docListItem()

        DocLink(title: "DV-045", destination: "doc:tarwin/decisions/dv/dv-045-msi-programming-treats-the-capability-as-one-function-ee122f4d").docListItem()

        DocLink(title: "DV-046", destination: "doc:tarwin/decisions/dv/dv-046-pcie-advanced-error-reporting-separates-correctable-e22ec649").docListItem()

        DocLink(title: "DV-047", destination: "doc:tarwin/decisions/dv/dv-047-sr-iov-enablement-validates-the-exact-numvfs-specific-74d02653").docListItem()

        DocLink(title: "DV-048", destination: "doc:tarwin/decisions/dv/dv-048-resizable-bar-selection-scans-architected-encodings-31-fda94324").docListItem()

        DocLink(title: "DV-049", destination: "doc:tarwin/decisions/dv/dv-049-virtio-blk-restart-replay-keeps-a-monotonic-driver-5101289d").docListItem()

        DocLink(title: "DV-050", destination: "doc:tarwin/decisions/dv/dv-050-pcie-l1-2-timing-uses-the-larger-port-9e5a1ee7").docListItem()

        DocLink(title: "DV-051", destination: "doc:tarwin/decisions/dv/dv-051-virtio-net-restart-is-direction-and-epoch-bound-886d0485").docListItem()

        DocLink(title: "DV-052", destination: "doc:tarwin/decisions/dv/dv-052-driver-power-calls-are-serialized-per-node-and-ce0e516e").docListItem()

        DocLink(title: "DV-053", destination: "doc:tarwin/decisions/dv/dv-053-family-client-recovery-uses-a-strictly-newer-endpoint-f6dab560").docListItem()

        DocLink(title: "DV-054", destination: "doc:tarwin/decisions/dv/dv-054-hardware-registry-hot-plug-reconciliation-builds-987e51b7").docListItem()

        DocLink(title: "DV-055", destination: "doc:tarwin/decisions/dv/dv-055-devicekit-manager-provider-plane-adjacency-is-persistent-f8b9857b").docListItem()

        DocLink(title: "DV-056", destination: "doc:tarwin/decisions/dv/dv-056-stable-node-identities-are-blake3-derive-key-truncations-28fe5bf6").docListItem()

        DocLink(title: "DV-057", destination: "doc:tarwin/decisions/dv/dv-057-driver-health-is-scheduled-per-process-instance-with-ccb478f7").docListItem()

        DocLink(title: "DV-058", destination: "doc:tarwin/decisions/dv/dv-058-the-canonical-hardware-bus-path-of-a-device-7cbf5bec").docListItem()

        DocLink(title: "DV-059", destination: "doc:tarwin/decisions/dv/dv-059-devicekit-status-is-a-deterministic-ascending-boot-node-320530e1").docListItem()

        DocLink(title: "DV-060", destination: "doc:tarwin/decisions/dv/dv-060-camerasensor-and-imagesignalprocessor-endpoints-have-b246754c").docListItem()

        DocLink(title: "DV-061", destination: "doc:tarwin/decisions/dv/dv-061-a-replacement-driver-s-failed-start-during-the-1b368ea5").docListItem()

        DocLink(title: "DV-062", destination: "doc:tarwin/decisions/dv/dv-062-pcie-shared-virtual-addressing-is-enabled-only-when-b3c15068").docListItem()

        DocLink(title: "DV-063", destination: "doc:tarwin/decisions/dv/dv-063-virtio-input-initialization-queries-the-complete-evdev-54eaaefc").docListItem()

        DocLink(title: "DV-064", destination: "doc:tarwin/decisions/dv/dv-064-recording-backed-simulation-consumes-one-contiguous-single-3c1b8fac").docListItem()

        DocLink(title: "DV-065", destination: "doc:tarwin/decisions/dv/dv-065-a-recording-backed-simulated-device-exposes-mmio-and-ef41e4ae").docListItem()

        DocLink(title: "DV-066", destination: "doc:tarwin/decisions/dv/dv-066-devicekit-fuzz-campaigns-are-deterministic-byte-input-e5204017").docListItem()

        DocLink(title: "DV-067", destination: "doc:tarwin/decisions/dv/dv-067-virtio-input-used-ring-entries-are-untrusted-even-3cc860a7").docListItem()

        DocLink(title: "DV-068", destination: "doc:tarwin/decisions/dv/dv-068-a-match-dictionary-mask-form-uses-the-appendix-f2628c09").docListItem()

        DocLink(title: "DV-069", destination: "doc:tarwin/decisions/dv/dv-069-device-policy-overrides-are-committed-to-the-devicekit-c2fb69e5").docListItem()

        DocLink(title: "DV-070", destination: "doc:tarwin/decisions/dv/dv-070-traditional-virtio-balloon-page-ownership-is-an-exact-0c768db6").docListItem()

        DocLink(title: "DV-071", destination: "doc:tarwin/decisions/dv/dv-071-usb-enumeration-evidence-is-validated-as-a-fail-1bb0c179").docListItem()

        DocLink(title: "DV-072", destination: "doc:tarwin/decisions/dv/dv-072-virtio-net-scatter-gather-transmit-records-are-vector-eae11387").docListItem()

        DocLink(title: "DV-073", destination: "doc:tarwin/decisions/dv/dv-073-virtio-balloon-free-page-reporting-ownership-is-exact-7463a88e").docListItem()

        DocLink(title: "DV-074", destination: "doc:tarwin/decisions/dv/dv-074-virtio-balloon-free-page-hinting-is-a-conservative-c37cbe29").docListItem()

        DocLink(title: "DV-075", destination: "doc:tarwin/decisions/dv/dv-075-virtio-balloon-free-page-hinting-uses-the-specification-0b0ecc67").docListItem()

        DocLink(title: "DV-076", destination: "doc:tarwin/decisions/dv/dv-076-device-tree-wired-interrupt-enumeration-follows-dtspec-s-0b35fce7").docListItem()

        DocLink(title: "DV-077", destination: "doc:tarwin/decisions/dv/dv-077-a-driver-api-version-is-representable-only-from-26c44754").docListItem()

        DocLink(title: "DV-078", destination: "doc:tarwin/decisions/dv/dv-078-risc-v-wired-interrupt-enumeration-distinguishes-legacy-70f9205f").docListItem()

        DocLink(title: "DV-079", destination: "doc:tarwin/decisions/dv/dv-079-driver-launch-composition-revalidates-the-exact-signed-0f87f86e").docListItem()

        DocLink(title: "DV-080", destination: "doc:tarwin/decisions/dv/dv-080-driver-api-sunset-scheduling-is-exact-monthly-train-df56910d").docListItem()

        DocLink(title: "DV-081", destination: "doc:tarwin/decisions/dv/dv-081-driver-consumable-families-are-a-closed-subset-of-b40fef26").docListItem()

        DocLink(title: "DV-082", destination: "doc:tarwin/decisions/dv/dv-082-the-smmuv3-backend-translates-every-slot-s-dma-5ca47dd0").docListItem()

        DocLink(title: "DV-083", destination: "doc:tarwin/decisions/dv/dv-083-the-vt-d-scalable-mode-backend-keeps-each-27c39e4f").docListItem()

        DocLink(title: "DV-084", destination: "doc:tarwin/decisions/dv/dv-084-the-risc-v-iommu-backend-translates-every-slot-5c0ea8ff").docListItem()

        DocLink(title: "DV-085", destination: "doc:tarwin/decisions/dv/dv-085-acpi-machines-are-enumerated-from-the-namespace-by-bb6448fc").docListItem()

        DocLink(title: "DV-086", destination: "doc:tarwin/decisions/dv/dv-086-firmware-byte-code-is-untrusted-input-with-fixed-540f649f").docListItem()

        DocLink(title: "DV-087", destination: "doc:tarwin/decisions/dv/dv-087-an-acpi-method-is-exposed-to-deviceslot-firmwarecall-469a0f10").docListItem()

        DocLink(title: "DV-088", destination: "doc:tarwin/decisions/dv/dv-088-the-amd-vi-backend-translates-every-slot-s-152f1073").docListItem()

        DocLink(title: "DV-089", destination: "doc:tarwin/decisions/dv/dv-089-a-dma-group-that-shares-process-address-spaces-3e8e2bc4").docListItem()

        DocLink(title: "DV-090", destination: "doc:tarwin/decisions/dv/dv-090-wired-pci-interrupts-on-an-acpi-machine-are-0e0e993b").docListItem()

        DocLink(title: "DV-091", destination: "doc:tarwin/decisions/dv/dv-091-tarwindevice-never-allocates-the-whole-module-compiles-6594f7e3").docListItem()

        DocLink(title: "DV-092", destination: "doc:tarwin/decisions/dv/dv-092-firmware-interpretation-is-its-own-module-tarwinfirmware-ce935515").docListItem()

        DocLink(title: "DV-093", destination: "doc:tarwin/decisions/dv/dv-093-the-kernel-s-device-inventory-is-composed-by-d5540cf0").docListItem()

        DocLink(title: "DV-094", destination: "doc:tarwin/decisions/dv/dv-094-the-kernel-programs-an-acpi-interrupt-link-device-7bcb4dc2").docListItem()

        DocLink(title: "DV-095", destination: "doc:tarwin/decisions/dv/dv-095-dmacallplatform-mappinned-is-told-whether-the-caller-s-e24708d8").docListItem()

        DocLink(title: "DV-096", destination: "doc:tarwin/decisions/dv/dv-096-the-native-kernel-s-deviceslot-objects-are-owned-b65761dd").docListItem()

        DocLink(title: "DV-097", destination: "doc:tarwin/decisions/dv/dv-097-the-native-kernel-s-mmiorange-objects-belong-to-867ea943").docListItem()

        DocLink(title: "DV-098", destination: "doc:tarwin/decisions/dv/dv-098-the-native-kernel-s-iommudomain-and-dmabuffer-objects-35e4a237").docListItem()

        DocLink(title: "DV-099", destination: "doc:tarwin/decisions/dv/dv-099-the-native-kernel-s-interrupt-objects-belong-to-05c7ea56").docListItem()

        DocLink(title: "DV-100", destination: "doc:tarwin/decisions/dv/dv-100-kerneldevicecontext-conforms-to-firmwarecallcontext-so-7f88f257").docListItem()

        DocLink(title: "DV-101", destination: "doc:tarwin/decisions/dv/dv-101-kerneldevicecontext-conforms-to-doorbellcallcontext-so-a0d5f7f6").docListItem()

        DocLink(title: "DV-102", destination: "doc:tarwin/decisions/dv/dv-102-transparent-driver-restart-in-the-native-kernel-is-841a3732").docListItem()

        DocLink(title: "DV-103", destination: "doc:tarwin/decisions/dv/dv-103-ends-of-a-restart-that-section-19-6-a473d31a").docListItem()

        DocLink(title: "DV-104", destination: "doc:tarwin/decisions/dv/dv-104-transparent-driver-restart-reaches-the-block-layer-and-a756b039").docListItem()

        DocLink(title: "DV-105", destination: "doc:tarwin/decisions/dv/dv-105-a-device-devicekit-gives-up-kerneldevicerestarts-abandon-f959dc36").docListItem()

        DocLink(title: "DV-106", destination: "doc:tarwin/decisions/dv/dv-106-section-19-2-gives-a-driver-configuration-access-cf5cb2b9").docListItem()

        DocLink(title: "DV-107", destination: "doc:tarwin/decisions/dv/dv-107-section-19-4-rule-1-gives-each-device-0ddde314").docListItem()

        DocLink(title: "DV-108", destination: "doc:tarwin/decisions/dv/dv-108-section-19-1-enumerates-the-devices-a-device-e2088dcb").docListItem()

        DocLink(title: "DV-109", destination: "doc:tarwin/decisions/dv/dv-109-devicekit-md-appendix-a-2-defines-the-match-5c8c859e").docListItem()

        DocLink(title: "DV-110", destination: "doc:tarwin/decisions/dv/dv-110-section-19-4-rule-2-says-dmabuffer-create-234a2497").docListItem()

        DocLink(title: "DV-111", destination: "doc:tarwin/decisions/dv/dv-111-section-19-4-rule-2-names-no-structure-1cf5b5a4").docListItem()

        DocLink(title: "DV-112", destination: "doc:tarwin/decisions/dv/dv-112-section-18-1-makes-interrupt-remapping-mandatory-on-52056350").docListItem()

        DocLink(title: "DV-113", destination: "doc:tarwin/decisions/dv/dv-113-sections-18-1-and-18-2-rule-3-50642375").docListItem()

        DocLink(title: "DV-114", destination: "doc:tarwin/decisions/dv/dv-114-section-18-1-makes-interrupt-remapping-mandatory-on-e5c2a50f").docListItem()

        DocLink(title: "DV-115", destination: "doc:tarwin/decisions/dv/dv-115-section-19-2-gives-deviceslot-reset-kind-the-cab967f5").docListItem()

        DocLink(title: "DV-116", destination: "doc:tarwin/decisions/dv/dv-116-section-34-1-names-driver-restart-under-load-ee27c273").docListItem()

        DocLink(title: "DV-117", destination: "doc:tarwin/decisions/dv/dv-117-section-19-1-says-the-registry-s-changes-78079678").docListItem()

        DocLink(title: "DV-118", destination: "doc:tarwin/decisions/dv/dv-118-section-19-1-has-enumeration-record-every-device-a460ef4b").docListItem()

        DocLink(title: "DV-119", destination: "doc:tarwin/decisions/dv/dv-119-section-34-1-lists-hot-plug-and-surprise-9f086df8").docListItem()

        DocLink(title: "DV-120", destination: "doc:tarwin/decisions/dv/dv-120-tarwin-md-section-19-2-lists-the-deviceslot-63d431a0").docListItem()

        DocLink(title: "DV-121", destination: "doc:tarwin/decisions/dv/dv-121-legacy-mode-vt-d-joins-the-kernel-dma-fa769437").docListItem()

        DocLink(title: "DV-122", destination: "doc:tarwin/decisions/dv/dv-122-deviceroot-createslot-root-node-driver-is-the-first-89d9291f").docListItem()

        DocLink(title: "DV-123", destination: "doc:tarwin/decisions/dv/dv-123-the-deviceroot-registry-surface-is-three-more-calls-eb7f0cf6").docListItem()

        DocLink(title: "DV-124", destination: "doc:tarwin/decisions/dv/dv-124-libtesseranative-exposes-the-complete-deviceroot-wire-as-5a38086b").docListItem()

        DocLink(title: "DV-125", destination: "doc:tarwin/decisions/dv/dv-125-devicekit-peer-to-peer-dma-consent-is-continuing-5b0b1bb9").docListItem()

        DocLink(title: "DV-126", destination: "doc:tarwin/decisions/dv/dv-126-peer-dma-consent-reservations-are-reference-counted-in-fb3fb046").docListItem()

        DocLink(title: "DV-127", destination: "doc:tarwin/decisions/dv/dv-127-deviceroot-node-word-15-is-the-hardware-revision-b649e81b").docListItem()

        DocLink(title: "DV-128", destination: "doc:tarwin/decisions/dv/dv-128-projecthardwarenode-is-the-single-projection-from-a-f4133e52").docListItem()

        DocLink(title: "DV-129", destination: "doc:tarwin/decisions/dv/dv-129-devicerootinventorymirror-is-the-devicekit-manager-s-pure-3bb85249").docListItem()

        DocLink(title: "DV-130", destination: "doc:tarwin/decisions/dv/dv-130-virtio-net-transmit-checksum-placement-understands-802-1q-f997fa4e").docListItem()

        DocLink(title: "DV-131", destination: "doc:tarwin/decisions/dv/dv-131-a-virtio-net-transmit-checksum-offload-is-published-f8784581").docListItem()

        DocLink(title: "DV-132", destination: "doc:tarwin/decisions/dv/dv-132-virtio-net-host-tcp-segmentation-is-negotiated-as-8ddec2b0").docListItem()

        DocLink(title: "DV-133", destination: "doc:tarwin/decisions/dv/dv-133-virtio-net-receive-tcp-segmentation-is-negotiated-as-8e6db36c").docListItem()

        DocLink(title: "DV-134", destination: "doc:tarwin/decisions/dv/dv-134-virtio-net-udp-segmentation-transmit-uses-host-uso-661ec796").docListItem()

        DocLink(title: "DV-135", destination: "doc:tarwin/decisions/dv/dv-135-virtio-net-receive-udp-segmentation-is-negotiated-as-98d5e8e6").docListItem()

        DocLink(title: "DV-136", destination: "doc:tarwin/decisions/dv/dv-136-virtio-blk-multi-queue-is-feature-bit-12-39e3f913").docListItem()

        DocLink(title: "DV-137", destination: "doc:tarwin/decisions/dv/dv-137-virtio-net-multi-queue-is-negotiated-as-ctrl-348445f9").docListItem()

        DocLink(title: "DV-138", destination: "doc:tarwin/decisions/dv/dv-138-acpi-dsd-device-properties-enter-the-section-19-72f9cd8d").docListItem()

        DocLink(title: "DV-139", destination: "doc:tarwin/decisions/dv/dv-139-virtio-net-configurable-rss-queue-identifiers-are-bea217a9").docListItem()

        DocLink(title: "DV-140", destination: "doc:tarwin/decisions/dv/dv-140-the-single-port-virtio-console-driver-acknowledges-exactly-314350e0").docListItem()

        DocLink(title: "DV-141", destination: "doc:tarwin/decisions/dv/dv-141-virtio-net-multi-queue-composition-is-a-validated-d4f0d884").docListItem()

        DocLink(title: "DV-142", destination: "doc:tarwin/decisions/dv/dv-142-pcifunctionpower-is-the-pci-power-endpoint-behind-8eaed3b4").docListItem()

        DocLink(title: "DV-147", destination: "doc:tarwin/decisions/dv/dv-147-replacement-backoff-timers-are-shell-owned-exact-tokens-46be4315").docListItem()

        DocLink(title: "DV-143", destination: "doc:tarwin/decisions/dv/dv-143-transparent-restart-containment-starts-at-the-failure-e023b916").docListItem()

        DocLink(title: "DV-144", destination: "doc:tarwin/decisions/dv/dv-144-the-devicekit-manager-s-restart-center-retires-a-12d23b75").docListItem()

        DocLink(title: "DV-145", destination: "doc:tarwin/decisions/dv/dv-145-the-restart-state-memory-object-uses-a-typed-38b4b7af").docListItem()

        DocLink(title: "DV-146", destination: "doc:tarwin/decisions/dv/dv-146-reset-containment-escalates-function-level-bus-platform-e1b1b0cd").docListItem()

        DocLink(title: "DV-148", destination: "doc:tarwin/decisions/dv/dv-148-restart-state-zeroing-is-an-exact-token-asynchronous-9c706be2").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
