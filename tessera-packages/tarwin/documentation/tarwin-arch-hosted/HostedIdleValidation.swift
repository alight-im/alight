import DocKit

/// Conceptual contract of hosted idle-state validation: tarwin-power's
/// production admission, entry, withdrawal and fallback path over the hosted
/// machine's real idle firmware, and why the evidence is development evidence
/// rather than reference-ISA acceptance of a platform's power states.
@DocPage(title: "Hosted idle validation", path: "tarwin/arch-hosted/idle-validation")
enum HostedIdleValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Sections 12.7 and 26.1 divide idle behavior between the kernel and the architecture. tarwin-power owns selection, withdrawal, fallback to the architectural wait and residency accounting; the architecture owns what a state does to the processor: how it is entered, what ends the stay, how long the processor takes to run code again and what the state takes away while the processor is in it. The hosted machine models exactly the architecture half, so the production chain can run without a scripted port. `TarwinArchHostedPower` is deliberately thin: it converts the target-independent `IdleEntry` and `IdleStay` enumerations member for member and otherwise exposes the machine's own firmware admission, rejection, denial, wake and context-loss behavior.
        """#)

        DocText("States are entered as firmware describes them").docHeading(1).tocID("firmware-described-entry")

        DocText(#"""
        The kernel does not enter a state by its place in a table. It makes the call the firmware tables name for the state, with the parameter they give: on a PSCI platform the power state of `arm,psci-suspend-param` or the `_LPI` entry register. The hosted machine reproduces that indirection exactly. Installing a table assigns each state the power state firmware would know it by, to the microsecond, so two states that differ only below firmware's resolution are one power state and the same number names the same state on every CPU for as long as the machine lasts. A withdrawal test cannot pass by guessing the table index: the production path must read the entry description back through `idleEntry(cpu:index:)`, construct its `CPUIdleState` from the firmware power state and reach the machine through the firmware-call boundary. The machine's own counters — calls made, invalid parameters, one-shot denials — are the firmware's bookkeeping, not the harness's.
        """#)

        DocText(#"""
        MONITOR/MWAIT hints and processor-control port reads are the x64 entry mechanisms. The hosted machine has no such instruction and no I/O ports, so admission answers false for them and entry rejects them. This is what makes the production admission pass meaningful evidence: `withdrawUnenterable` must withdraw exactly the states the machine cannot enter — no more, because withdrawing a usable state would cost the machine its deep sleep, and no fewer, because an admitted call the machine then rejects would surface as a runtime failure rather than a boot-time table edit.
        """#)

        DocText("Rejection, denial and refusal are distinct answers").docHeading(1).tocID("distinct-refusals")

        DocText(#"""
        Real firmware answers an idle call in more ways than yes and no, and the production path depends on the distinction. A parameter that is not a power state of the calling CPU, or names a state the firmware does not take although its tables describe it, is rejected: the state can never be entered, so tarwin-power withdraws it and falls back to the architectural wait for this stay. A denial is transient — firmware busy with something it waits for — so nothing is withdrawn and nothing is powered down. A refusal because the processor still holds what the state would lose is the kernel's own mistake, never a firmware opinion. The hosted machine keeps the three apart in `HostedIdleEntryStay`, and the port conversion collapses none of them, because tarwin-power's fallback policy is correct only when it can tell a state that does not exist from a state that was not entered this once.
        """#)

        DocText("What a stay costs and what it takes away").docHeading(1).tocID("stay-cost-context")

        DocText(#"""
        A wake already pending at entry means the state is never entered: the processor kept everything and paid no latency, which the stay evidence reports as `woken` rather than a zero-length stay. Otherwise the processor runs code again one exit latency after the later of the wake event and the end of its entry, so never later than the state's wake latency after the event, and nothing is delivered to it in between. On a manual machine counter these moments are exact: the test advances the counter and observes entry, wake and resumption timestamps rather than measuring host wall time.
        """#)

        DocText(#"""
        A state that loses context powers the processor down. What the kernel left in registers — the per-CPU base, the interrupt mask, the comparator, the address space, the performance counters and the mitigation controls — is kept, as a port that saves and restores them around the firmware call keeps it. What the processor merely cached is gone: the translation cache is empty, the branch predictor holds nothing, the protection-key register is open again and the performance request is firmware's again. Because floating-point and vector registers are not part of what is kept, such a state is refused while a thread frame is loaded or a kernel floating-point bracket is open, while a writable alias onto protected data is open, or while ordinary interrupts are unmasked. These refusals are the section 12.7 entry rules as machine behavior: a port that entered the state anyway would silently destroy the interrupted context, so the machine makes the mistake visible instead.
        """#)

        DocText("Capabilities decide how deep a suspended processor may go").docHeading(1).tocID("suspend-capabilities")

        DocText(#"""
        Suspend-to-idle and connected standby park a processor in its deepest state the machine can bring it back from. That selection is a capabilities question, not a latency one: a state whose entry stops the local timer is available only when something outside the processor's own comparator can wake it, and a state that powers the processor down is available only when the port keeps the kernel's register context. The hosted machine answers both affirmatively — its wake alarm and the other processors' interrupts reach a processor whose timer stopped, and the port contract saves and restores what the kernel left in registers — and `HostedIdleCapabilities` states the two promises in tarwin-power's shape member for member. The hosted validation drives production `suspendState` selection over the machine's real firmware tables rather than restating the booleans: with the port's full capabilities the selection reaches the deepest power-down state, without the broadcast-wake promise the timer-stopping state drops out, and without the context-restore promise every power-down state drops out. Each answer changes because the capability changed, which is what makes the wiring evidence rather than a coincidence of one machine's table.
        """#)

        DocText("Residency belongs to the hardware and the book alike").docHeading(1).tocID("residency-accounting")

        DocText(#"""
        The machine keeps per-CPU, per-state counts of completed stays and their total ticks, as hardware residency counters do; a state that was asked for but not entered is not a stay, and a stay in progress when a table is replaced is counted against the table it began in. tarwin-power's `IdleResidencyBook` is the kernel's own accounting over the same entries. The hosted validation is exact about the separation: the book's cost is fixed per entry — benchmarked at 128 and 1024 entries so a regression that scanned residency history would be visible — while the machine's counters are evidence the entry really reached the firmware boundary on the entering CPU and no other.
        """#)

        DocText("What the tests and the conformance row prove").docHeading(1).tocID("what-tests-prove")

        DocText(#"""
        The port tests run tarwin-power's production `CPUIdleStateSet` over a two-processor machine with a retention state and a deep state, never a scripted `IdleEntryPort`. Admission withdraws only the x64-only state; a normal entry passes through the firmware-call boundary exactly once on the entering CPU; a one-shot firmware denial falls back to the architectural wait for that stay while withdrawing nothing, so the retried entry reaches the firmware again with the denial count spent; and a firmware rejection of the deep state drives withdrawal and architectural fallback in the same stay, with the firmware's invalid-call count as independent evidence. The supplemental conformance row `hosted.power.idle-entry` carries the same chain into the hosted registry on a freshly booted machine: production admission withdraws the unsupported state, normal entry reaches hosted firmware, and rejection withdraws and falls back. The row's `hosted.` prefix records what it is — power architecture behavior validated in user-mode development evidence, not a reference platform's idle-state acceptance. Oscillator interaction with real power states, actual power consumption and the wake behavior of physical interrupt lines remain outside what a hosted machine can prove.
        """#)
    }
}
