import DocKit

/// Conceptual contract of hosted frequency-actuation validation: production
/// power policy reaches real hosted request registers and machine frequency
/// transitions rather than a closure owned by a test.
@DocPage(title: "Hosted frequency validation", path: "tarwin/arch-hosted/frequency")
enum HostedFrequencyValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Frequency control is a security, power and scheduling boundary at once. Sections 12.7 and 26.4 do not ask the scheduler what frequency it prefers as a bookkeeping fact: they require the chosen operating point to reach the hardware that controls the CPU cluster, with refusal and transition latency visible. A hosted validation case that only records the requested number in a closure would prove the arithmetic of tarwin-power and nothing about the architecture port. The hosted frequency chain therefore ends in the machine's performance request registers, whose coordination rules and transition times are machine state.
        """#)

        DocText("The register is the hardware fact").docHeading(1).tocID("register-hardware-fact")

        DocText(#"""
        The hosted machine models the two coordination shapes firmware describes. In an `anyCPU` cluster the CPUs share one request register, so a write by the requesting CPU is visible through every member's architectural readback. In an `everyCPU` cluster each executing CPU has its own register and hardware follows the highest request among the CPUs that execute. The control value is not an array index: the validation intentionally uses values whose order differs from frequency order, so the production `FrequencyControlPoint` table and not a convenient ordinal decides what is written.
        """#)

        DocText(#"""
        tarwin-power's `HostedFrequencyActuator` owns policy above that edge. It validates the machine's cluster, point and control descriptions once, pins the actuator tables, chooses the control for the requested frequency and applies pending writes on the CPU that owns the register. The hosted conformance case does not reimplement those decisions. It installs one shared-register cluster and one per-CPU cluster, constructs the production actuator, and observes only machine-readable facts: register contents, write counts, pending CPU status, refusal counters and the frequency the machine later delivers.
        """#)

        DocText("Remote convergence is interrupt behavior").docHeading(1).tocID("remote-convergence")

        DocText(#"""
        A CPU cannot write another CPU's performance register. When a request is made from outside an `everyCPU` cluster, the actuator publishes the request and prompts the member CPUs through the machine's reschedule interrupt. Those CPUs run real hosted polling loops; their interrupt handler is the production `applyPending` path. Convergence evidence therefore includes both member registers receiving the same control and the actuator's pending set draining. The machine's foreign-request counter remains zero, proving that no adapter secretly wrote across the ownership boundary.
        """#)

        DocText(#"""
        The effective answer is also hardware evidence. A shared-register write that the calling CPU can perform immediately reports only the machine's transition latency. A request that requires remote application adds the composition's stated remote delay. After manual machine time advances by the transition latency, the cluster's delivered frequency is the requested operating point. A pass is impossible if the actuator reports success without the register write, if convergence leaves a pending CPU, or if the machine delivers a different frequency.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        The conformance registry carries this chain as `hosted.power.frequency-actuation`. Its prefix matters: the row is supplemental hosted development evidence, not native acceptance for a reference platform. It exists so the port is continuously linked into the same execution surface as the idle, time, memory, device and boot validation rows. A port left only in package tests can silently stop compiling into the hosted conformance composition; a registered row fails instead.
        """#)

        DocText(#"""
        The validation does not measure physical power consumption, voltage transition behavior, firmware thermal throttling or the latency of a real PSCI, SCMI or model-specific-register write. Those remain hardware and emulator acceptance questions. What it closes is the hosted composition seam: production power policy now acts on observable hosted register hardware with exact coordination, refusal accounting and transition outcomes rather than on a test-owned substitute.
        """#)
    }
}
