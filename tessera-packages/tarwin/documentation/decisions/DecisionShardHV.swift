import DocKit

/// Navigation for the `HV` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "HV decision shard", path: "tarwin/decisions/shards/hv")
enum DecisionShardHV {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("HV decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 37 Tarwin implementation decision pages whose identifier prefix is HV.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "HV-037", destination: "doc:tarwin/decisions/hv/hv-037-rv64-nested-stage-one-memory-extensions-are-explicit-8e864e04").docListItem()

        DocLink(title: "HV-036", destination: "doc:tarwin/decisions/hv/hv-036-rv64-nested-stage-one-translation-exposes-zicfiss-shadow-cf71c945").docListItem()

        DocLink(title: "HV-035", destination: "doc:tarwin/decisions/hv/hv-035-nestedtvisaexitqualification-is-the-exact-architecture-65a5592e").docListItem()

        DocLink(title: "HV-001", destination: "doc:tarwin/decisions/hv/hv-001-reserve-pin-before-installing-mappings-do-not-recycle-acd1fdd5").docListItem()

        DocLink(title: "HV-002", destination: "doc:tarwin/decisions/hv/hv-002-require-confidential-guest-attestation-require-independent-211c74d2").docListItem()

        DocLink(title: "HV-003", destination: "doc:tarwin/decisions/hv/hv-003-x64-port-i-o-exits-are-decoded-from-8ecfc54a").docListItem()

        DocLink(title: "HV-011", destination: "doc:tarwin/decisions/hv/hv-011-the-dirty-ring-representation-is-a-bounded-power-d31a2240").docListItem()

        DocLink(title: "HV-004", destination: "doc:tarwin/decisions/hv/hv-004-before-interrupt-remapping-x64-device-interrupt-messages-71d24021").docListItem()

        DocLink(title: "HV-005", destination: "doc:tarwin/decisions/hv/hv-005-virtual-machine-creation-configuration-validates-only-dc3ddfa1").docListItem()

        DocLink(title: "HV-006", destination: "doc:tarwin/decisions/hv/hv-006-x64-interrupt-routing-is-resolved-in-two-stages-cb7f3ffc").docListItem()

        DocLink(title: "HV-007", destination: "doc:tarwin/decisions/hv/hv-007-the-vgicv3-and-its-are-fixed-size-value-948ab135").docListItem()

        DocLink(title: "HV-008", destination: "doc:tarwin/decisions/hv/hv-008-the-x64-local-apic-timer-is-explicit-time-15147e1f").docListItem()

        DocLink(title: "HV-009", destination: "doc:tarwin/decisions/hv/hv-009-the-arm-virtual-timer-is-explicit-time-fixed-4d3ff609").docListItem()

        DocLink(title: "HV-010", destination: "doc:tarwin/decisions/hv/hv-010-the-risc-v-vs-timer-is-explicit-time-4619d6ad").docListItem()

        DocLink(title: "HV-012", destination: "doc:tarwin/decisions/hv/hv-012-x64-mmio-exits-decode-scalar-mov-family-instructions-ee0b6b64").docListItem()

        DocLink(title: "HV-013", destination: "doc:tarwin/decisions/hv/hv-013-freestanding-hypervisor-debug-guests-carry-a-minimal-b3dee684").docListItem()

        DocLink(title: "HV-014", destination: "doc:tarwin/decisions/hv/hv-014-hypercall-exits-carry-the-architectural-trigger-and-3492a87c").docListItem()

        DocLink(title: "HV-015", destination: "doc:tarwin/decisions/hv/hv-015-the-train-private-typed-hypervisor-syscall-abi-encodes-2972e8aa").docListItem()

        DocLink(title: "HV-016", destination: "doc:tarwin/decisions/hv/hv-016-the-production-composition-between-an-arm-virtual-timer-e245b017").docListItem()

        DocLink(title: "HV-017", destination: "doc:tarwin/decisions/hv/hv-017-svm-host-mode-is-offered-only-when-cpuid-e2499504").docListItem()

        DocLink(title: "HV-018", destination: "doc:tarwin/decisions/hv/hv-018-x64-tsc-scaling-is-one-value-type-covering-385a6e14").docListItem()

        DocLink(title: "HV-019", destination: "doc:tarwin/decisions/hv/hv-019-the-paravirtual-interface-reuses-the-formats-existing-31a4899e").docListItem()

        DocLink(title: "HV-020", destination: "doc:tarwin/decisions/hv/hv-020-direct-interrupt-injection-on-aarch64-uses-gicv4-1-6da3bbfa").docListItem()

        DocLink(title: "HV-021", destination: "doc:tarwin/decisions/hv/hv-021-virtualcpu-getregisters-setregisters-name-three-sets-set-0-d176f7c2").docListItem()

        DocLink(title: "HV-022", destination: "doc:tarwin/decisions/hv/hv-022-register-set-3-exists-on-x64-only-and-bc557dc8").docListItem()

        DocLink(title: "HV-023", destination: "doc:tarwin/decisions/hv/hv-023-after-a-wait-for-interrupt-exit-the-vcpu-be83ca04").docListItem()

        DocLink(title: "HV-024", destination: "doc:tarwin/decisions/hv/hv-024-the-guest-visible-x64-local-apic-is-x64localapicregisters-ff046f24").docListItem()

        DocLink(title: "HV-025", destination: "doc:tarwin/decisions/hv/hv-025-the-intel-vcpu-run-path-is-vmxguestcpu-tarwin-8ec20250").docListItem()

        DocLink(title: "HV-026", destination: "doc:tarwin/decisions/hv/hv-026-vmxguestcpu-is-exercised-on-a-vmx-processor-by-3acc316b").docListItem()

        DocLink(title: "HV-027", destination: "doc:tarwin/decisions/hv/hv-027-x64apicbus-allocates-nothing-it-is-a-view-over-e430dd06").docListItem()

        DocLink(title: "HV-028", destination: "doc:tarwin/decisions/hv/hv-028-virtualcpu-getregisters-setregisters-name-three-more-sets-545d3a1e").docListItem()

        DocLink(title: "HV-029", destination: "doc:tarwin/decisions/hv/hv-029-the-kernel-bounds-a-machine-s-virtual-cpus-62189df6").docListItem()

        DocLink(title: "HV-030", destination: "doc:tarwin/decisions/hv/hv-030-section-23-3-s-create-call-carries-a-16b2bdb8").docListItem()

        DocLink(title: "HV-031", destination: "doc:tarwin/decisions/hv/hv-031-section-23-3-leaves-three-corners-of-the-ea098c6b").docListItem()

        DocLink(title: "HV-032", destination: "doc:tarwin/decisions/hv/hv-032-a-refused-device-assignment-installation-is-unwound-before-d771602c").docListItem()

        DocLink(title: "HV-033", destination: "doc:tarwin/decisions/hv/hv-033-virtualcpu-getregisters-setregisters-refuse-a-register-set-c34826c8").docListItem()

        DocLink(title: "HV-034", destination: "doc:tarwin/decisions/hv/hv-034-nested-virtualization-is-one-architecture-neutral-trap-and-28fc35a6").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
