import DocKit

/// Navigation for the `AH` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "AH decision shard", path: "tarwin/decisions/shards/ah")
enum DecisionShardAH {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("AH decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 86 Tarwin implementation decision pages whose identifier prefix is AH.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "AH-081", destination: "doc:tarwin/decisions/ah/ah-081-tarwinarchhostedsched-in-tarwin-arch-hosted-kernel-ports-cb4b5bff").docListItem()

        DocLink(title: "AH-082", destination: "doc:tarwin/decisions/ah/ah-082-hostedschedulerfrequencyhardware-in-tarwinarchhostedsched-e3bbb4a9").docListItem()

        DocLink(title: "AH-001", destination: "doc:tarwin/decisions/ah/ah-001-tarwin-arch-hosted-carries-the-hosted-architecture-port-867bfff3").docListItem()

        DocLink(title: "AH-002", destination: "doc:tarwin/decisions/ah/ah-002-a-hosted-virtual-cpu-is-executed-by-one-23da5da6").docListItem()

        DocLink(title: "AH-003", destination: "doc:tarwin/decisions/ah/ah-003-hosted-interrupt-priority-is-two-bands-ordinary-and-dd7ac140").docListItem()

        DocLink(title: "AH-004", destination: "doc:tarwin/decisions/ah/ah-004-a-device-line-delivered-to-the-handler-is-ab5f04db").docListItem()

        DocLink(title: "AH-005", destination: "doc:tarwin/decisions/ah/ah-005-a-waiting-remote-call-remotecall-wait-true-keeps-c31fd448").docListItem()

        DocLink(title: "AH-006", destination: "doc:tarwin/decisions/ah/ah-006-the-hosted-counter-counts-nanoseconds-of-the-host-793195a5").docListItem()

        DocLink(title: "AH-007", destination: "doc:tarwin/decisions/ah/ah-007-hosted-kernel-stacks-are-mapped-larger-than-the-6883c3ff").docListItem()

        DocLink(title: "AH-008", destination: "doc:tarwin/decisions/ah/ah-008-a-hosted-machine-context-is-a-host-thread-5441becc").docListItem()

        DocLink(title: "AH-009", destination: "doc:tarwin/decisions/ah/ah-009-hostedsleepbackend-blocks-the-calling-host-thread-in-a-4800c868").docListItem()

        DocLink(title: "AH-010", destination: "doc:tarwin/decisions/ah/ah-010-a-hostedaddressspace-maps-user-pages-onto-caller-owned-c5ab0fec").docListItem()

        DocLink(title: "AH-011", destination: "doc:tarwin/decisions/ah/ah-011-the-scheduler-s-machine-boundary-is-hostedschedulermachine-f1574ad1").docListItem()

        DocLink(title: "AH-012", destination: "doc:tarwin/decisions/ah/ah-012-restore-thread-and-enteridle-only-load-the-frame-4d574c47").docListItem()

        DocLink(title: "AH-013", destination: "doc:tarwin/decisions/ah/ah-013-a-lazy-unit-sve-sme-amx-is-used-8e5f6437").docListItem()

        DocLink(title: "AH-014", destination: "doc:tarwin/decisions/ah/ah-014-a-panic-s-halt-is-two-calls-that-241b6c8f").docListItem()

        DocLink(title: "AH-015", destination: "doc:tarwin/decisions/ah/ah-015-the-hosted-hardware-watchdog-hostedwatchdog-with-the-f335584a").docListItem()

        DocLink(title: "AH-016", destination: "doc:tarwin/decisions/ah/ah-016-hosted-memory-errors-section-18-5-are-reported-6e5334e2").docListItem()

        DocLink(title: "AH-017", destination: "doc:tarwin/decisions/ah/ah-017-ownership-of-a-host-page-for-section-18-4d470881").docListItem()

        DocLink(title: "AH-018", destination: "doc:tarwin/decisions/ah/ah-018-a-hosted-synchronous-exception-section-18-4-is-b39795b1").docListItem()

        DocLink(title: "AH-019", destination: "doc:tarwin/decisions/ah/ah-019-a-hosted-machine-resets-once-hostedmachine-reset-and-e7db3b0a").docListItem()

        DocLink(title: "AH-020", destination: "doc:tarwin/decisions/ah/ah-020-hostedpanichardware-has-the-members-of-panicplatform-that-d24bae1a").docListItem()

        DocLink(title: "AH-021", destination: "doc:tarwin/decisions/ah/ah-021-message-signalled-vectors-on-the-hosted-machine-are-3b4c9292").docListItem()

        DocLink(title: "AH-022", destination: "doc:tarwin/decisions/ah/ah-022-system-suspend-on-the-hosted-machine-suspend-swift-fd37c143").docListItem()

        DocLink(title: "AH-023", destination: "doc:tarwin/decisions/ah/ah-023-the-hosted-machine-models-the-predictor-state-section-4291f4dd").docListItem()

        DocLink(title: "AH-024", destination: "doc:tarwin/decisions/ah/ah-024-the-hosted-machine-models-shadow-stacks-shadowstack-swift-f628702f").docListItem()

        DocLink(title: "AH-025", destination: "doc:tarwin/decisions/ah/ah-025-protected-kernel-data-on-the-hosted-machine-abb2dcb9").docListItem()

        DocLink(title: "AH-026", destination: "doc:tarwin/decisions/ah/ah-026-device-memory-on-the-hosted-machine-devicememory-swift-21df9598").docListItem()

        DocLink(title: "AH-027", destination: "doc:tarwin/decisions/ah/ah-027-performance-counters-on-the-hosted-machine-performance-164a84bb").docListItem()

        DocLink(title: "AH-028", destination: "doc:tarwin/decisions/ah/ah-028-cpu-idle-states-on-the-hosted-machine-idlestates-ebb64cb5").docListItem()

        DocLink(title: "AH-029", destination: "doc:tarwin/decisions/ah/ah-029-the-hosted-iommu-iommu-swift-is-a-hostediommu-cb6c8d04").docListItem()

        DocLink(title: "AH-030", destination: "doc:tarwin/decisions/ah/ah-030-beside-hostedaddressspace-which-invalidates-for-its-caller-7406d11d").docListItem()

        DocLink(title: "AH-031", destination: "doc:tarwin/decisions/ah/ah-031-cpu-frequency-on-the-hosted-machine-operatingpoints-swift-6507147a").docListItem()

        DocLink(title: "AH-032", destination: "doc:tarwin/decisions/ah/ah-032-the-hosted-machine-models-memory-tagging-memorytagging-48b612c9").docListItem()

        DocLink(title: "AH-033", destination: "doc:tarwin/decisions/ah/ah-033-the-hosted-port-has-virtualization-hardware-virtualization-c20014d0").docListItem()

        DocLink(title: "AH-034", destination: "doc:tarwin/decisions/ah/ah-034-shared-virtual-addressing-on-the-hosted-iommu-6d044799").docListItem()

        DocLink(title: "AH-035", destination: "doc:tarwin/decisions/ah/ah-035-peer-to-peer-dma-on-the-hosted-iommu-ce8bbb8a").docListItem()

        DocLink(title: "AH-036", destination: "doc:tarwin/decisions/ah/ah-036-large-pages-on-the-hosted-translation-hardware-a22439df").docListItem()

        DocLink(title: "AH-037", destination: "doc:tarwin/decisions/ah/ah-037-the-guest-and-same-core-rows-of-section-fadaa6dc").docListItem()

        DocLink(title: "AH-038", destination: "doc:tarwin/decisions/ah/ah-038-execution-protection-on-the-hosted-machine-8479fb39").docListItem()

        DocLink(title: "AH-039", destination: "doc:tarwin/decisions/ah/ah-039-debug-registers-on-the-hosted-machine-debughardware-swift-702fe375").docListItem()

        DocLink(title: "AH-040", destination: "doc:tarwin/decisions/ah/ah-040-soft-reboot-on-the-hosted-machine-softreboot-swift-ac95836b").docListItem()

        DocLink(title: "AH-041", destination: "doc:tarwin/decisions/ah/ah-041-the-hosted-performance-monitoring-unit-as-registers-4f26e582").docListItem()

        DocLink(title: "AH-042", destination: "doc:tarwin/decisions/ah/ah-042-a-hosted-cpu-s-lazy-vector-units-are-ffb7dc7b").docListItem()

        DocLink(title: "AH-043", destination: "doc:tarwin/decisions/ah/ah-043-the-hosted-machine-models-heat-from-what-the-f5865a8c").docListItem()

        DocLink(title: "AH-044", destination: "doc:tarwin/decisions/ah/ah-044-time-hardware-on-the-hosted-machine-timehardware-swift-c4aadc82").docListItem()

        DocLink(title: "AH-045", destination: "doc:tarwin/decisions/ah/ah-045-the-hosted-root-of-trust-rootoftrust-swift-digest-a96a0c6a").docListItem()

        DocLink(title: "AH-046", destination: "doc:tarwin/decisions/ah/ah-046-sessions-policies-and-sealed-storage-in-the-hosted-1aca35e7").docListItem()

        DocLink(title: "AH-047", destination: "doc:tarwin/decisions/ah/ah-047-direct-injection-of-virtual-interrupts-on-the-hosted-fda5f34b").docListItem()

        DocLink(title: "AH-048", destination: "doc:tarwin/decisions/ah/ah-048-the-serial-port-of-the-hosted-machine-serialport-e4d22173").docListItem()

        DocLink(title: "AH-049", destination: "doc:tarwin/decisions/ah/ah-049-protection-keys-on-the-hosted-machine-protectionkeys-swift-3d0b5b20").docListItem()

        DocLink(title: "AH-050", destination: "doc:tarwin/decisions/ah/ah-050-hostedusercopy-has-the-bulk-members-of-usercopyprimitive-f1fa133d").docListItem()

        DocLink(title: "AH-051", destination: "doc:tarwin/decisions/ah/ah-051-hostedtpmwindow-rootoftrustwindow-swift-is-the-root-of-d9082926").docListItem()

        DocLink(title: "AH-052", destination: "doc:tarwin/decisions/ah/ah-052-the-cpu-s-entropy-instruction-on-the-hosted-c47e54c3").docListItem()

        DocLink(title: "AH-053", destination: "doc:tarwin/decisions/ah/ah-053-tarwin-as-a-guest-on-the-hosted-machine-667182ae").docListItem()

        DocLink(title: "AH-054", destination: "doc:tarwin/decisions/ah/ah-054-a-pci-express-hierarchy-on-the-hosted-machine-7068b5f6").docListItem()

        DocLink(title: "AH-055", destination: "doc:tarwin/decisions/ah/ah-055-confidential-guests-on-the-hosted-machine-625b39a6").docListItem()

        DocLink(title: "AH-056", destination: "doc:tarwin/decisions/ah/ah-056-nested-virtualization-on-the-hosted-machine-follows-feat-f14a99fb").docListItem()

        DocLink(title: "AH-057", destination: "doc:tarwin/decisions/ah/ah-057-the-hosted-platform-s-firmware-error-store-3768cb12").docListItem()

        DocLink(title: "AH-058", destination: "doc:tarwin/decisions/ah/ah-058-the-hosted-machine-s-firmware-tables-sections-5-9e03ed74").docListItem()

        DocLink(title: "AH-059", destination: "doc:tarwin/decisions/ah/ah-059-the-hosted-machine-models-uefi-runtime-services-sections-bd1d3e52").docListItem()

        DocLink(title: "AH-060", destination: "doc:tarwin/decisions/ah/ah-060-section-5-2-has-the-firmware-tables-be-07df6042").docListItem()

        DocLink(title: "AH-061", destination: "doc:tarwin/decisions/ah/ah-061-section-5-2-allows-a-soc-secure-element-6bee0126").docListItem()

        DocLink(title: "AH-062", destination: "doc:tarwin/decisions/ah/ah-062-sections-12-7-item-1-and-26-4-dafa2551").docListItem()

        DocLink(title: "AH-063", destination: "doc:tarwin/decisions/ah/ah-063-section-32-limits-a-system-to-64-numa-b80685b6").docListItem()

        DocLink(title: "AH-064", destination: "doc:tarwin/decisions/ah/ah-064-section-19-3-has-mmiorange-map-map-registers-081d0837").docListItem()

        DocLink(title: "AH-065", destination: "doc:tarwin/decisions/ah/ah-065-section-6-7-names-the-firmware-call-that-edc64bbf").docListItem()

        DocLink(title: "AH-066", destination: "doc:tarwin/decisions/ah/ah-066-sections-13-6-to-13-8-and-13-ecbb1794").docListItem()

        DocLink(title: "AH-067", destination: "doc:tarwin/decisions/ah/ah-067-section-4-2-lets-the-early-console-of-01383763").docListItem()

        DocLink(title: "AH-068", destination: "doc:tarwin/decisions/ah/ah-068-section-17-1-has-the-counter-calibrated-at-98f5c945").docListItem()

        DocLink(title: "AH-069", destination: "doc:tarwin/decisions/ah/ah-069-section-10-2-gives-the-system-call-registers-6615cccb").docListItem()

        DocLink(title: "AH-070", destination: "doc:tarwin/decisions/ah/ah-070-sections-12-7-and-26-1-have-a-5a44d1a9").docListItem()

        DocLink(title: "AH-071", destination: "doc:tarwin/decisions/ah/ah-071-section-19-2-has-the-kernel-refuse-configuration-0f50251d").docListItem()

        DocLink(title: "AH-072", destination: "doc:tarwin/decisions/ah/ah-072-section-19-2-lists-power-domains-and-reset-d6fd6942").docListItem()

        DocLink(title: "AH-073", destination: "doc:tarwin/decisions/ah/ah-073-section-8-3-has-interrupts-and-exceptions-run-099ad404").docListItem()

        DocLink(title: "AH-074", destination: "doc:tarwin/decisions/ah/ah-074-tarwinarchhostedmachine-depends-on-kcore-alone-so-its-378ce317").docListItem()

        DocLink(title: "AH-075", destination: "doc:tarwin/decisions/ah/ah-075-section-23-4-names-tsc-offset-and-scaling-e9056b64").docListItem()

        DocLink(title: "AH-076", destination: "doc:tarwin/decisions/ah/ah-076-section-23-3-names-port-i-o-x64-d42bbde7").docListItem()

        DocLink(title: "AH-077", destination: "doc:tarwin/decisions/ah/ah-077-the-hosted-pci-device-port-also-carries-tarwin-344ad30a").docListItem()

        DocLink(title: "AH-078", destination: "doc:tarwin/decisions/ah/ah-078-a-hosted-platform-device-behind-one-power-domain-71b46ce0").docListItem()

        DocLink(title: "AH-079", destination: "doc:tarwin/decisions/ah/ah-079-hostedpcidevicecontrol-tarwin-arch-hosted-kernel-ports-ecaf4e17").docListItem()

        DocLink(title: "AH-080", destination: "doc:tarwin/decisions/ah/ah-080-hosted-pci-hot-plug-slots-model-the-register-0bb9ca3b").docListItem()

        DocLink(title: "AH-083", destination: "doc:tarwin/decisions/ah/ah-083-the-hosted-machine-s-storage-controller-is-a-a5c2c948").docListItem()

        DocLink(title: "AH-084", destination: "doc:tarwin/decisions/ah/ah-084-the-hosted-nvme-controller-implements-format-nvm-for-2b4a8de7").docListItem()

        DocLink(title: "AH-085", destination: "doc:tarwin/decisions/ah/ah-085-tarwin-arch-hosted-conformance-tarwinhostedconformance-is-7dfa0568").docListItem()

        DocLink(title: "AH-086", destination: "doc:tarwin/decisions/ah/ah-086-hostedsecureelementmailbox-itself-has-tarwin-boot-s-4c7172df").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
