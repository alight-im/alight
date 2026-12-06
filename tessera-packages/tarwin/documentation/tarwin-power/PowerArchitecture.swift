import DocKit

/// Architectural guide to Tarwin power management: the package layers, the
/// serialized ownership boundaries and the evidence each layer supplies.
@DocPage(title: "Tarwin power architecture", path: "tarwin/power/architecture")
enum PowerArchitectureGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin power management is not one object that suspends the machine. It is a set of fixed-capacity mechanisms with deliberately narrow ownership: a validated dependency plane orders device transitions, a wake gate carries exactly one accepted wake cause, wake locks and wake alarms inhibit or terminate sleep, thermal zones produce one fail-closed evaluation, frequency actuators make ceilings real, and process-energy accounting attributes work without scanning machine history. The kernel spaces serialize those mechanisms; board or hosted-machine composition supplies the small parts that only the machine can know.
        """#)

        DocText("Layers").docHeading(1).tocID("layers")

        DocText(#"""
        `TarwinPower` is the portable mechanism layer. It contains no allocation-owning convenience containers and no platform policy hidden in defaults. Tables are caller pinned, handles are generationed, and hot paths follow intrusive live-object lists, heaps or hash chains rather than empty capacity. This is what allows suspend admission, expiry, packet matching, thermal evaluation and energy export to remain bounded as the machine grows.
        """#)

        DocText(#"""
        `TarwinPowerFirmware` and `TarwinPowerACPI` decode firmware evidence. Devicetree and ACPI supply machine form, idle states, operating points, frequency coordination, thermal zones and thermal polling periods; devicetree also supplies validated clock, power-domain and regulator-supply links, regulator operating constraints, protection limits, suspend-state rows and reciprocal coupling graphs whose consumer-provider facts and validated rail envelopes feed device power ordering and controller composition after firmware nodes are mapped to DeviceKit devices. These decoders validate whole tables before writing output. Missing optional control evidence leaves a CPU undriven; malformed evidence is refused rather than partially trusted.
        """#)

        DocText(#"""
        `TarwinPowerDevices`, `TarwinPowerPolicy`, `TarwinPowerCalls` and the nested kernel packages connect the mechanisms to DeviceKit, the Power resource, system calls, kernel object lifetimes, deep timer lanes, logging, pressure publication and network packet wake. They are composition surfaces, not proof that a production kernel has pinned them. The coverage ledger is the authority for which machine composition currently consumes each surface.
        """#)

        DocText("Serialization and ownership").docHeading(1).tocID("serialization")

        DocText(#"""
        Power state transitions are exclusive because a transition cursor is noncopyable and the policy admits only one sleep or shutdown at a time. The power lock orders wake-lock expiry, wake-alarm admission and sleep tokens. The thermal lock orders zone input, evaluation, frequency programming, scheduler enforcement, PowerInfo revision and pressure publication. Leaf locks protect the power page and pressure fan-out so publication cannot reorder ahead of the state it describes.
        """#)

        DocText(#"""
        Object lifetime is deliberately separate from assertion lifetime. A wake lock stops blocking sleep when it expires or is revoked, but the object remains queryable until its last handle closes. A wake alarm survives process death because its purpose is to resume or relaunch the requester. A wake-source registration armed for suspend cannot vanish while the machine may need it to validate the pending wake; teardown deferred until disarm is part of the power contract, not an implementation convenience.
        """#)

        DocText("Failure shape").docHeading(1).tocID("failure-shape")

        DocText(#"""
        Every transition distinguishes pre-effect refusal from a point of no return. Sleep and shutdown suspend devices dependent before provider and resume the completed prefix in reverse order. Thermal input fails closed: missing, stale, future or contradictory input yields Critical rather than dropping the constraint. Firmware frequency input is likewise mandatory and independent of service policy; if no certified control point can satisfy it, dispatch is denied rather than left running above firmware's limit. Frequency hardware needs positive convergence evidence before the machine relies on the cheaper frequency-only enforcement step. Energy that cannot be modelled or settled is reported as unmodelled or as a gap, never as zero cost.
        """#)

        DocText(#"""
        Host tests, QEMU probes, Embedded object compilation and scale benchmarks are different evidence classes. They can pin behavior and cost, but they do not by themselves prove physical suspend endurance, real firmware register mutation, battery drain or reference-device acceptance. Documentation and review must keep that boundary exact.
        """#)
    }
}
