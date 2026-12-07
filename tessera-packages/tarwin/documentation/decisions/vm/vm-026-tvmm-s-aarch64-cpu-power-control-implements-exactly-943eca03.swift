import DocKit

/// DocKit conversion of `VM-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-026 — tvmm's aarch64 CPU power control implements exactly the PSCI 1.1 HVC profile it…", path: "tarwin/decisions/vm/vm-026-tvmm-s-aarch64-cpu-power-control-implements-exactly-943eca03")
enum DecisionVM026TvmmSAarch64CpuPowerControl943ECA03 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm's aarch64 CPU power control implements exactly the PSCI 1.1 HVC profile it supports: VERSION, FEATURES, CPU_OFF, CPU_ON 32/64, AFFINITY_INFO 32/64, MIGRATE_INFO_TYPE, SYSTEM_OFF, SYSTEM_RESET and SYSTEM_RESET2 32/64. CPU_SUSPEND, system suspend, migration, memory-protection and SYSTEM_OFF2 operations return NOT_SUPPORTED rather than simulating power semantics. Hot-plugged CPUs are machine-present but architecturally off; only the first `bootCount` CPUs are present and on at cold boot. CPU_ON accepts canonical MPIDR affinity bits (Aff0 through Aff3 only), derives the rectangular CPU index without copying host MPIDRs, narrows SMC32 operands, requires a four-byte-aligned entry inside explicit executable RAM (otherwise INVALID_ADDRESS), and marks the target on only after definite backend acceptance. A successful CPU_OFF does not resume the calling CPU. CPU_OFF and system transitions use the same pre-commit ownership rule. An accepted SYSTEM_OFF or reset is terminal and leaves INTERNAL_FAILURE in x0 if a host erroneously resumes; vendor SYSTEM_RESET2 types are opaque composition input, while reserved nonzero non-vendor types are invalid. The device-tree node publishes the backward-compatible `arm,psci-1.0` binding and method `hvc`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.2 requires other operating systems to boot under tvmm but does not name the aarch64 CPU power protocol. Linux's arm64 boot contract uses PSCI for SMP bring-up and system power transitions, so a truthful bounded implementation is required for W8. Refusing unsupported suspend operations preserves correctness because the firmware tree does not advertise idle states and a VMM must not pretend context-preserving or context-losing sleep occurred. Canonical affinity validation prevents MPIDR control bits from selecting a different CPU, and definite callbacks avoid the split state in which a vCPU was started or stopped while the power controller believes the opposite.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1517, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
