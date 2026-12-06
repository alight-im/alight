import DocKit

/// Navigation for the `IM` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "IM decision shard", path: "tarwin/decisions/shards/im")
enum DecisionShardIM {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("IM decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 59 Tarwin implementation decision pages whose identifier prefix is IM.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "IM-060", destination: "doc:tarwin/decisions/im/im-060-tarwin-image-verify-and-verifyimageartifact-are-the-7910330d").docListItem()

        DocLink(title: "IM-001", destination: "doc:tarwin/decisions/im/im-001-the-kernel-image-is-produced-by-tarwin-image-5ae6a00f").docListItem()

        DocLink(title: "IM-002", destination: "doc:tarwin/decisions/im/im-002-a-kernel-image-keeps-only-text-rodata-eh-03453fb8").docListItem()

        DocLink(title: "IM-003", destination: "doc:tarwin/decisions/im/im-003-the-linker-emits-the-unsigned-intermediate-only-notes-51ffe446").docListItem()

        DocLink(title: "IM-004", destination: "doc:tarwin/decisions/im/im-004-the-kernel-s-region-is-the-top-two-e954019f").docListItem()

        DocLink(title: "IM-005", destination: "doc:tarwin/decisions/im/im-005-startup-randomization-places-the-direct-map-allocator-f9cc58ae").docListItem()

        DocLink(title: "IM-006", destination: "doc:tarwin/decisions/im/im-006-the-kernel-admits-its-placement-itself-before-using-4cc4a35c").docListItem()

        DocLink(title: "IM-007", destination: "doc:tarwin/decisions/im/im-007-a-table-format-carries-the-width-of-its-8b9cb55f").docListItem()

        DocLink(title: "IM-008", destination: "doc:tarwin/decisions/im/im-008-tarwin-image-stage-is-a-host-tool-that-44251b7c").docListItem()

        DocLink(title: "IM-009", destination: "doc:tarwin/decisions/im/im-009-tarwin-image-link-role-kernel-system-executable-system-a7e6c20d").docListItem()

        DocLink(title: "IM-010", destination: "doc:tarwin/decisions/im/im-010-an-image-is-signed-in-two-steps-that-318253b4").docListItem()

        DocLink(title: "IM-011", destination: "doc:tarwin/decisions/im/im-011-the-kernel-is-composed-by-tessera-build-tarwin-4ee39d6c").docListItem()

        DocLink(title: "IM-012", destination: "doc:tarwin/decisions/im/im-012-the-bootstrap-has-two-stages-the-physical-stage-8e1445ab").docListItem()

        DocLink(title: "IM-013", destination: "doc:tarwin/decisions/im/im-013-code-that-runs-at-the-physical-placement-may-e63e3f87").docListItem()

        DocLink(title: "IM-014", destination: "doc:tarwin/decisions/im/im-014-the-stack-protector-s-guard-and-the-startup-8e3c6b09").docListItem()

        DocLink(title: "IM-015", destination: "doc:tarwin/decisions/im/im-015-per-architecture-the-composition-enables-only-what-the-d54670d3").docListItem()

        DocLink(title: "IM-016", destination: "doc:tarwin/decisions/im/im-016-every-kernel-module-is-compiled-with-the-architecture-a2205ac7").docListItem()

        DocLink(title: "IM-017", destination: "doc:tarwin/decisions/im/im-017-the-memory-stage-takes-the-storage-for-the-19915e75").docListItem()

        DocLink(title: "IM-018", destination: "doc:tarwin/decisions/im/im-018-after-the-memory-stage-the-first-thread-and-7e229327").docListItem()

        DocLink(title: "IM-019", destination: "doc:tarwin/decisions/im/im-019-kernelboottables-takes-table-pages-from-its-fixed-pool-7b840438").docListItem()

        DocLink(title: "IM-020", destination: "doc:tarwin/decisions/im/im-020-the-composed-kernel-defines-tarwin-panic-s-tarwin-d6205301").docListItem()

        DocLink(title: "IM-021", destination: "doc:tarwin/decisions/im/im-021-the-panic-record-region-is-the-first-memory-d8a70a4a").docListItem()

        DocLink(title: "IM-022", destination: "doc:tarwin/decisions/im/im-022-a-captured-processor-s-registers-are-the-words-472be9da").docListItem()

        DocLink(title: "IM-023", destination: "doc:tarwin/decisions/im/im-023-the-panic-reset-is-psci-system-reset-over-f837ed74").docListItem()

        DocLink(title: "IM-024", destination: "doc:tarwin/decisions/im/im-024-the-panic-path-s-time-is-the-architecture-11ed65bd").docListItem()

        DocLink(title: "IM-025", destination: "doc:tarwin/decisions/im/im-025-the-panic-path-is-exercised-by-a-build-4ac68009").docListItem()

        DocLink(title: "IM-026", destination: "doc:tarwin/decisions/im/im-026-the-composition-s-scheduler-stage-runs-after-the-61272e5b").docListItem()

        DocLink(title: "IM-027", destination: "doc:tarwin/decisions/im/im-027-the-boot-processor-s-run-queue-is-a-3c318f30").docListItem()

        DocLink(title: "IM-028", destination: "doc:tarwin/decisions/im/im-028-the-preempting-timer-is-the-processor-s-own-427c1d3a").docListItem()

        DocLink(title: "IM-029", destination: "doc:tarwin/decisions/im/im-029-device-registers-the-bootstrap-needs-the-interrupt-bff87f00").docListItem()

        DocLink(title: "IM-030", destination: "doc:tarwin/decisions/im/im-030-a-staged-boot-tarwin-image-stage-device-tree-37606dc9").docListItem()

        DocLink(title: "IM-031", destination: "doc:tarwin/decisions/im/im-031-preemption-is-exercised-by-a-build-variant-tarwin-9d888d7c").docListItem()

        DocLink(title: "IM-032", destination: "doc:tarwin/decisions/im/im-032-three-build-choices-make-the-link-time-stack-4294f847").docListItem()

        DocLink(title: "IM-033", destination: "doc:tarwin/decisions/im/im-033-the-kernel-heap-s-backing-is-taken-from-8baea0a5").docListItem()

        DocLink(title: "IM-034", destination: "doc:tarwin/decisions/im/im-034-freed-kernel-memory-is-quarantined-for-100-ms-f2b284aa").docListItem()

        DocLink(title: "IM-035", destination: "doc:tarwin/decisions/im/im-035-the-descriptor-of-allocatecounted-and-allocateunique-is-bdf29ec5").docListItem()

        DocLink(title: "IM-036", destination: "doc:tarwin/decisions/im/im-036-the-kernel-link-places-tarwin-stack-check-failed-32a950d9").docListItem()

        DocLink(title: "IM-037", destination: "doc:tarwin/decisions/im/im-037-the-kernel-heap-is-tarwin-mm-s-kernelheap-072a0a10").docListItem()

        DocLink(title: "IM-038", destination: "doc:tarwin/decisions/im/im-038-kernel-profile-pending-gains-a-line-only-in-4359d5ff").docListItem()

        DocLink(title: "IM-039", destination: "doc:tarwin/decisions/im/im-039-the-composition-starts-secondary-processors-6-7-after-f04b56fc").docListItem()

        DocLink(title: "IM-040", destination: "doc:tarwin/decisions/im/im-040-rv64-secondary-harts-start-through-sbi-hsm-hart-7ab02873").docListItem()

        DocLink(title: "IM-041", destination: "doc:tarwin/decisions/im/im-041-every-started-processor-schedules-the-composition-gives-91bffb34").docListItem()

        DocLink(title: "IM-042", destination: "doc:tarwin/decisions/im/im-042-remote-function-calls-18-3-in-the-composition-3f6ff302").docListItem()

        DocLink(title: "IM-043", destination: "doc:tarwin/decisions/im/im-043-x64-joins-the-remote-function-call-composition-before-f364df2e").docListItem()

        DocLink(title: "IM-044", destination: "doc:tarwin/decisions/im/im-044-secondary-processors-start-before-the-kernel-heap-is-34b93fe6").docListItem()

        DocLink(title: "IM-045", destination: "doc:tarwin/decisions/im/im-045-kernel-thread-shadow-storage-is-mapped-through-the-649497af").docListItem()

        DocLink(title: "IM-046", destination: "doc:tarwin/decisions/im/im-046-the-two-rv64-shadow-stack-extents-resident-in-08287e51").docListItem()

        DocLink(title: "IM-047", destination: "doc:tarwin/decisions/im/im-047-x64-s-boot-processor-activates-supervisor-cet-in-dc17f8b5").docListItem()

        DocLink(title: "IM-048", destination: "doc:tarwin/decisions/im/im-048-the-memory-stage-transition-context-is-the-boot-1be5c17c").docListItem()

        DocLink(title: "IM-049", destination: "doc:tarwin/decisions/im/im-049-on-an-architecture-without-memory-tagging-the-kernel-bcd1e20a").docListItem()

        DocLink(title: "IM-050", destination: "doc:tarwin/decisions/im/im-050-x64-s-processor-inventory-is-read-at-the-31216125").docListItem()

        DocLink(title: "IM-051", destination: "doc:tarwin/decisions/im/im-051-x64-s-secondary-processor-start-mechanism-reserves-two-bb3f0441").docListItem()

        DocLink(title: "IM-052", destination: "doc:tarwin/decisions/im/im-052-an-x64-secondary-processor-starts-through-a-copied-728ef7b9").docListItem()

        DocLink(title: "IM-053", destination: "doc:tarwin/decisions/im/im-053-a-relative-relocation-target-is-inside-the-kernel-46667c56").docListItem()

        DocLink(title: "IM-055", destination: "doc:tarwin/decisions/im/im-055-x64-s-acpi-multiprocessor-wakeup-mailbox-is-admitted-561ab061").docListItem()

        DocLink(title: "IM-056", destination: "doc:tarwin/decisions/im/im-056-the-x64-composition-uses-the-acpi-multiprocessor-wakeup-4fa69ff9").docListItem()

        DocLink(title: "IM-057", destination: "doc:tarwin/decisions/im/im-057-eh-frame-and-eh-frame-hdr-remain-in-7ec36d1d").docListItem()

        DocLink(title: "IM-058", destination: "doc:tarwin/decisions/im/im-058-the-kernel-composition-s-thread-namespace-is-machine-e736cb5f").docListItem()

        DocLink(title: "IM-059", destination: "doc:tarwin/decisions/im/im-059-the-shootdown-conformance-probe-reads-the-probe-address-e63ff6f2").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
