import DocKit

/// Thermal policy and frequency-enforcement concepts, including event-driven firmware input.
@DocPage(title: "Thermal zones and frequency", path: "tarwin/power/thermal-frequency")
enum ThermalFrequencyGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Thermal policy is an evidence pipeline. Firmware or sensors register zones with monotonic thresholds, owners record samples, one evaluation produces a machine-wide band, frequency actuators lower ceilings, and the scheduler enforces the result. The policy must fail closed because cooling mistakes are not symmetric: retaining obsolete input is more dangerous than briefly reporting Critical.
        """#)

        DocText("Zone evidence").docHeading(1).tocID("zone-evidence")

        DocText(#"""
        A thermal zone is generationed owner-scoped state. `fair`, `serious` and `critical` must be strictly ordered and a sample carries the time it was measured. Evaluation walks live zones rather than capacity. Missing samples, stale samples, timestamps from the future and invalid owner input make the result incomplete; incomplete input is Critical. Zones can be removed, but removal is explicit owner mutation rather than silent loss.
        """#)

        DocText(#"""
        ACPI thermal zones are firmware evidence, not policy truth. Boot decoding reads `_TMP`, `_CRT`, `_HOT`, `_PSV` and `_AC0` through `_AC9` as whole-zone evidence and converts decikelvin to millidegrees Celsius. Dynamic `Notify` events then update that evidence: `0x80` re-reads `_TMP`, `0x81` re-reads and replaces the trip set, and `0x82` reports a cooling-device association change. If replacement evidence cannot be evaluated or represented, the old sample is invalidated. Tarwin does not pretend that stale temperature evidence is current merely because the old values once parsed.
        """#)

        DocText(#"""
        The router itself is fixed-capacity and interrupt-path-shaped. A node hash and a zone hash both point at live bindings, duplicate routes are refused, and lookup cost is pinned by scale benchmark. Device-association notifications are preserved as outcomes even though zone ownership does not include cooling-device attachment; a cooling-policy composer must consume them.
        """#)

        DocText("Frequency enforcement").docHeading(1).tocID("frequency")

        DocText(#"""
        The thermal actuator computes per-cluster ceilings from the evaluated band. Fair operation does not constrain hardware. Serious lowers big or boost-capable clusters before critical limits, Critical uses the strongest available ceiling, and Emergency uses the emergency clamp. Performance floor and cluster topology are explicit inputs so the same policy does not silently become machine-specific.
        """#)

        DocText(#"""
        Frequency hardware has its own validity contract. Actuation is complete only after programming reports success and positive convergence evidence shows the hardware reached the programmed ceiling. In-force evaluation first uses hardware state; after proven convergence it may use the cheaper frequency-only path. Scheduler publication, PowerInfo revision and pressure fan-out remain ordered under the thermal lock so observers cannot see enforcement before the state that caused it.
        """#)

        DocText(#"""
        Dynamic firmware limits are a third ceiling beside the thermal band and the power service's policy ceiling. ACPI `_PPC` supplies the present firmware limit; the governor stores it separately because clearing service policy must not clear machine evidence, and clearing firmware must not change service policy. Processor `Notify` 0x80 re-reads `_PPC`; because a `_PSD` domain is one frequency decision, the enforced ACPI input is the lowest valid limit among the cluster's members. The composition keeps the continuous limit as scheduler state but asks the actuator for the greatest certified control point not above it. If no certified point satisfies the limit, the limit remains installed and no new dispatch slice is admitted. If firmware says the input changed but its re-read fails, the input is invalid rather than cleared or trusted stale: dispatch remains closed until a valid read. Silently staying at the old frequency would run above firmware's constraint, while inventing an uncertified lower write would lie to the hardware contract.
        """#)

        DocText("What the package deliberately does not decide").docHeading(1).tocID("not-policy")

        DocText(#"""
        The package does not invent cooling-device attachments, fan curves or product skin-temperature policy. It validates and represents ACPI/devicetree evidence, derives conservative thermal bands, and exposes composition surfaces for machine policy. Product-specific passive cooling coefficients and fan ownership must be explicit composition inputs, not hidden defaults inside the generic registry.
        """#)
    }
}
