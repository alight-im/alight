import DocKit

/// DocKit conversion of `VM-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-031 — tvmm's machine runtime is the single serialized exit-dispatch boundary between the §23…", path: "tarwin/decisions/vm/vm-031-tvmm-s-machine-runtime-is-the-single-serialized-f10842e3")
enum DecisionVM031TvmmSMachineRuntimeIsTheF10842E3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm's machine runtime is the single serialized exit-dispatch boundary between the §23 hypervisor syscall ABI and the §24 device/platform models; it does not link tarwin-hv kernel internals. The native backend completes the exact stopped exit through `TvmmCpuBackend`: MMIO loads include target-register writeback, stores and hypercalls include instruction completion, and port completions carry their exact scalar transaction. Runtime admission requires one coherent page-aligned RAM/ECAM/PCI-memory composition, a one-bus 1 MiB ECAM window and distinct boot vCPU backends. ECAM and BAR accesses are decoded exactly once: holes in the PCI window have ordinary bus semantics (all-ones reads, ignored writes), device failure or overlapping BAR decode is terminal machine corruption, and completion failure after a device effect is never retried. tvmm has no port-I/O devices, so scalar x64 port holes use ordinary all-ones/ignored bus semantics, including a non-iterative REP-prefixed scalar access; string I/O remains unsupported rather than approximated. AArch64 HVC #0 exits are the PSCI control plane. CPU_ON/CPU_OFF act only through backend acceptance, terminal system transitions first prepare the exact erroneous-resume x0 value atomically, and the terminal state remains latched until the machine owner reports a completed architectural reset; reset restores boot CPUs online and keeps hot-added backing present but off.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24 requires one reference machine over the hypervisor API but does not state where MMIO, port-I/O and hypercall exits become device effects or how partial completion is prevented. A single serialized boundary is the root fix for split device/vCPU state. Treating holes and failures distinctly preserves normal PCI/x86 probing behavior without letting backend corruption masquerade as an absent device, while exact completion ownership is required because a device write cannot be undone after the trapped instruction fails to retire. PSCI terminal latching follows the power-state contract: until reset has actually completed there are two possible machine states and fail-closed behavior is the only coherent one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1690, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
