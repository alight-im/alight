import DocKit

/// Conceptual contract for suspend, resume, wake proof, wake locks and wake alarms.
@DocPage(title: "Suspend and wake", path: "tarwin/power/suspend-wake")
enum SuspendWakeGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Suspend is a transaction over dependent-before-provider device order. Admission is exclusive, wake locks can still veto before the point of no return, wake sources are armed while the transition is live, and exactly one wake gate may accept proof after the machine resumes. Shutdown shares the dependency mechanics but is terminal and never resumes the completed device prefix.
        """#)

        DocText("Transition ordering").docHeading(1).tocID("ordering")

        DocText(#"""
        The device power plane validates dependencies once at build time. Suspend walks the topological order so every consumer is quiesced before the provider it depends on. If a step fails, the completed prefix is resumed in the opposite direction before control returns. This is the difference between a recoverable pre-effect refusal and silent partial power loss. Policy composition must retain the transition cursor while it runs: the cursor is noncopyable precisely so two transitions cannot interleave device effects.
        """#)

        DocText(#"""
        Wake evidence is not a boolean guessed after the fact. The wake gate receives candidate causes, each with its independently machine-validated proof. Exactly one cause is accepted and the registration that carried it is disarmed. A stale generation, duplicate acceptance or absent evidence is rejected. Firmware wake bytes and platform event channels are machine composition inputs; the gate only preserves the causal evidence contract.
        """#)

        DocText("Inhibition and scheduled wake").docHeading(1).tocID("inhibition")

        DocText(#"""
        Wake locks are short-lived assertions with explicit expiry. Expiry is evaluated from the live heap rather than by scanning capacity, so the sleep-admission question stays bounded when many objects have closed or expired. A lock object can outlive its assertion because callers still need to inspect or close it, but the assertion no longer inhibits sleep after expiry or revocation.
        """#)

        DocText(#"""
        Wake alarms are durable intent, not ordinary process state. They are armed in the kernel alarm registry, survive process death and hold the information needed to resume or relaunch the requester. Timer hardware programs only the earliest live alarm lane. When that lane fires, the alarm terminates suspension or wakes the system; unregistering and re-arming update the hardware lane rather than appending history.
        """#)

        DocText("Network wake").docHeading(1).tocID("network")

        DocText(#"""
        Network wake has three separate questions: what may wake the machine, what packet shape proves it and which process receives the result. The Wake resource owns armed source state and pattern registration. The net-wake plane classifies link, unicast, broadcast, multicast, magic-packet and registered byte-mask matches without payload copies or allocation. The kernel network wake surface binds that classifier to object lifetime and deferral rules. A packet can terminate suspension only when both the source is armed and packet evidence matches; counting traffic is not proof.
        """#)

        DocText(#"""
        ACPI GPE and devicetree wake evidence supply machine-specific wake wiring. `acpiDeviceWakeResources` preserves the exact `_PRW` event form, deepest sleep state, ordered power resources and supplementary `_S0W` state; `deviceTreeWakeSources` preserves the exact node, phandle and enabled bit of `wakeup-source`. Neither decoder decides policy, because the same wake-capable device can be user-disabled, source-disabled or temporarily disarmed. Composition must preserve those distinctions or user wake preference becomes inseparable from firmware capability.
        """#)
    }
}
