import DocKit

/// Conceptual contract of Tarwin-as-a-guest validation on the hosted
/// machine: how the hypervisor model, the hosted-time port and tarwin-time's
/// production paravirtual implementation fit together.
@DocPage(title: "Hosted paravirtual guest validation", path: "tarwin/arch-hosted/paravirtual-guest-validation")
enum HostedParavirtualGuestValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 23.7 is bidirectional. Tarwin can host virtual machines, but a Tarwin kernel can also be the guest of another hypervisor and must then detect that hypervisor, read its clock and steal-time evidence, and use kick and yield hints instead of spinning blindly. The hosted machine models exactly that situation: `installHypervisor` makes the machine a guest before any processor is online, the test or harness plays the hypervisor through `hypervisorPreempt`, `hypervisorSchedule`, `pauseGuest` and `resumeGuest`, and the guest side reads only the facilities the installed hypervisor offered.
        """#)

        DocText("The port boundary").docHeading(1).tocID("port-boundary")

        DocText(#"""
        `TarwinArchHostedTime` is deliberately a port, not a second paravirtual implementation. tarwin-time owns the production evidence rules: bounded x64 CPUID detection, SMCCC and SBI discovery, fixed-point clock scaling, lane-bound steal evidence, spin policy and exact kick/yield operand encoding. The hosted port presents the machine's hypervisor through those architecture-shaped inputs. CPUID leaf 1 has no hypervisor bit on bare metal, the machine's signature is exposed in signature order, SMCCC discovery answers only the installed steal-time evidence, and Tarwin's SBI hint extension is present only when the machine offers the pair of directed hints. Positive evidence is therefore never manufactured by the port.
        """#)

        DocText(#"""
        Invocation crosses the same boundary in the opposite direction. Production `ParavirtualHints` validates machine shape and feature evidence and emits one x64, Arm or rv64 register tuple. The port's hypercall operation decodes exactly that tuple and calls the hosted machine's `kick` or directed `yieldToHypervisor`. A malformed call, an absent facility or a target the machine refuses completes nonzero; it is never reinterpreted as success. Invalid processor numbers are rejected by the production encoder before any hypercall is made.
        """#)

        DocText("Clock and steal-time ownership").docHeading(1).tocID("clock-steal")

        DocText(#"""
        The hosted machine has one invariant counter, but guest time is not simply that counter. A whole-machine pause counts in the counter while the hypervisor holds every virtual processor, and the paravirtual clock excludes it. The port expresses the machine's counter stamp and pause-adjusted nanoseconds as a production fixed-point sample whose scale is exactly one nanosecond per counter tick, then evaluates it with tarwin-time's own modular arithmetic. The conformance case advances a manual counter across a real pause and requires guest time to stand still over the pause and continue monotonically after it.
        """#)

        DocText(#"""
        Steal time has a narrower publication rule. While a virtual processor is still preempted, the time currently being stolen is the hypervisor's in-progress accounting, not a completed guest-visible record. When the processor is scheduled again the machine publishes the total into its record. The machine exposes that published record by CPU so another lane can build tarwin-time's `ParavirtualStealEvidence` without copying private in-progress state. The evidence remains lane-bound: the CPU number, total and tri-state preemption meaning travel together, which is what the production spin policy requires before it may yield to a lock holder.
        """#)

        DocText("Executable evidence").docHeading(1).tocID("executable-evidence")

        DocText(#"""
        The hosted conformance registry carries the four section 34 guest rows. `hv.guest.detect` proves bare-metal absence, malformed platform refusal, exact Tarwin and foreign feature detection and no online platform mutation. `hv.guest.pv-clock` proves pause exclusion and stable production scaling. `hv.guest.steal-time` creates a real preemption of a working hosted processor, requires the open interval to remain unpublished, requires exact publication when it ends and then composes production `StealTimeAccrual` so stolen time is charged to no thread. `hv.guest.spin-yield` requires production spin policy to choose a directed yield from lane evidence, the encoded yield to run the preempted processor, one kick to wake a paravirtual waiter even when remembered before the wait, and an invalid CPU to remain distinct evidence.
        """#)

        DocText(#"""
        These rows are hosted development evidence, not native hypervisor acceptance. They do not prove CPUID, HVC or ECALL instruction execution on aarch64, x64 or rv64 hardware, nor do they yet prove a linked Tarwin kernel consuming the same lane in its scheduler, locks and clocks. Their purpose is narrower and useful: the production algorithms and the hosted machine now meet at one continuously tested boundary, so a regression in either side is deterministic and close to the code that caused it. The remaining production gap is composition in the kernel packages that must consume these primitives on a real boot.
        """#)
    }
}
