import DocKit

/// Conceptual contract of hosted kernel-security admission validation: the
/// hosted CPU supplies observable hardening and speculation evidence to
/// tarwin-security's production all-or-nothing boot decision.
@DocPage(title: "Hosted security-admission validation", path: "tarwin/arch-hosted/security-admission")
enum HostedSecurityAdmissionValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin does not admit a machine to run user code one mitigation at a time. Sections 25.1, 25.2 and 25.8 form one all-or-nothing boundary: boot-chain security evidence, address randomization, every CPU's hardening outcomes, the train-versioned speculation table and kernel key-object storage are accepted together or the boot is refused. A hosted test that hand-writes a complete `CpuHardeningState` or `CpuSpeculationState` proves the algebra of that decision, but not that the hosted architecture port can produce the evidence from the CPU it is validating. `TarwinArchHostedSecurity` closes that seam.
        """#)

        DocText("Evidence is derived on the CPU it describes").docHeading(1).tocID("per-cpu-evidence")

        DocText(#"""
        `HostedMachine.securityEvidence` must be called while executing on the hosted virtual CPU being admitted. It returns hardening and speculation evidence as one pair, so a composition cannot accidentally combine execution-control evidence gathered on one processor with mitigation evidence gathered on another. The helper `hostedKernelSecurityBoot` does not gather evidence centrally; a real boot produces each CPU's evidence on that CPU. It only splits the fixed population into the two arrays `KernelSecurityBoot` already consumes and invokes that production constructor once.
        """#)

        DocText(#"""
        The hosted machine is architecture-neutral, so the port takes a `HostedSecurityCPUProfile` for the architecture feature word and CPU-model identity the virtual CPU represents. That profile is not trusted for behavior the machine models. Execution prevention, user-access prevention, forward-edge integrity, backward-edge integrity, pointer authentication and the optional hosted shadow-stack outcome are removed from profile-supplied hardening bits and then added back only when the hosted CPU's own controls prove them. A test can therefore forget `setExecutionControls`, pointer-key installation or shadow-stack selection and the production boot must refuse, even when the profile claims every outcome. Heap tagging and permission-overlay use are different: enabling checking does not prove the heap tags allocations, and merely installing protection keys does not prove the protected-data writer uses them. Those outcomes remain explicit composition evidence, but the port still audits their hardware prerequisites — no checking or no keys means the asserted outcome cannot survive.
        """#)

        DocText("Speculation admission is boundary evidence, not a flag copy").docHeading(1).tocID("speculation-boundaries")

        DocText(#"""
        Speculation evidence exists only after `admitSpeculation` succeeds. A CPU whose model lacks the required prediction barrier or buffer-clearing mechanism produces no evidence at all; there is no weaker fallback word. Once admitted, the port maps the hosted model onto tarwin-security's mitigation classes. An installed user-entry control is branch-history boundary evidence whether it actively clears history or the model makes clearing unnecessary. Privilege isolation is enhanced branch isolation. Prediction-barrier hardware is the process-switch mitigation. An admitted guest control covers both guest edges because the edge either performs the needed flush or needs none through guest/host isolation and clean buffers.
        """#)

        DocText(#"""
        Some obligations are deliberately outside the hosted CPU model. Return-stack filling, user-index masking and the scheduler's core-placement discipline remain explicit platform evidence in the CPU profile. They are still passed through the same production admission rather than being assumed: omitting user-index masking or core scheduling for a sibling-leaking model makes `bootSpeculationAdmission` refuse the machine.
        """#)

        DocText("What the validation proves").docHeading(1).tocID("what-validation-proves")

        DocText(#"""
        The kernel-port tests prove the behavioral edges. A complete hosted aarch64 population feeds production `KernelSecurityBoot` and publishes the exact process-barrier, entry, guest-boundary and core-scheduling obligations of the QEMU software-model row. Machine-observed hardening cannot be forged through the profile; missing execution controls refuse the boot and leave keyring storage untouched. Memory tagging and permission-overlay composition evidence survive only when their hosted hardware prerequisites exist; faulting pointer authentication and hardware shadow-stack evidence follow the hosted mechanism rather than the profile. Unadmitted and unsupported speculation CPUs produce no evidence. x64 backward-edge evidence follows actual shadow-stack selection. A mismatched architecture model identity is never evidence for another architecture.
        """#)

        DocText(#"""
        The acceptance-case wiring also uses the port: `security.speculation-cpu-model` now feeds the production train-table admission and then the production all-or-nothing `KernelSecurityBoot` composition with evidence derived from the booted hosted CPU instead of only a hand-written active-mitigation word. This strengthens hosted development evidence, but it does not change its class. It is not reference-processor admission evidence and cannot substitute for aarch64, x64 or rv64 hardware suites.
        """#)

        DocText(#"""
        Evidence derivation is a per-CPU operation and is benchmarked at narrow and wide machine populations. Its cost must remain independent of the machine's CPU count; boot admission may scale with the number of evidence records because it must inspect every CPU exactly once, but producing one CPU's evidence must never scan the population.
        """#)
    }
}
