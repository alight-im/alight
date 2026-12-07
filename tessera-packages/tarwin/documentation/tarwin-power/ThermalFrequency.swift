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
        ACPI thermal zones are firmware evidence, not policy truth. Boot decoding reads `_TMP`, `_CRT`, `_HOT`, `_PSV` and `_AC0` through `_AC9` as whole-zone evidence and converts decikelvin to millidegrees Celsius. `_RTV` says whether those numbers are absolute at all: a nonzero value marks the zone relative to a basis firmware does not publish, so the comparison-only policy still applies inside the zone but the composition must never publish the numbers as temperatures or compare them with another zone's. `_NTT` is the notification granularity firmware uses, a decikelvin delta rather than a threshold. A basis object that cannot be read as the specification states it fails the zone closed, because samples whose basis is unknown can be trusted neither as absolute nor as relative. Cooling evidence stays distinct: `_PSL`, `_TZD` and legacy `_ALx` name passive processors, zone devices and active devices; `_TC1`, `_TC2`, `_TSP` and `_TFP` describe passive-control coefficients and sampling cadence in their firmware units; revision-zero `_ART` rows name fan-to-target maximum levels and `_TRT` rows name thermal influence and passive sampling relationships. ACPI says `_ART` supersedes `_ALx`, so the decoder does not surface both as competing active policy. Dynamic `Notify` events then update or route evidence: `0x80` re-reads `_TMP`, `0x81` re-reads and replaces the trip set, `0x82` reports a cooling-device list change, and `0x83` reports a thermal/active relationship-table change. If replacement evidence cannot be evaluated or represented, the old sample is invalidated. Tarwin does not pretend that stale temperature evidence is current merely because the old values once parsed.
        """#)

        DocText(#"""
        The router itself is fixed-capacity and interrupt-path-shaped. A node hash and a zone hash both point at live bindings, duplicate routes are refused, and lookup cost is pinned by scale benchmark. Device-list and relationship notifications are preserved as outcomes even though zone ownership does not include cooling-device attachment; the composition that owns cooling policy must consume them by re-reading the validated fixed relationship and device tables.
        """#)

        DocText(#"""
        Devicetree cooling evidence is likewise topology rather than policy. `deviceTreeThermalCooling` validates `#cooling-cells` providers in their exact two- or three-cell forms, preserves trip temperature and hysteresis, resolves each cooling map to a trip in the same thermal zone, and preserves the requested minimum and maximum cooling states exactly. The all-ones state cell remains the binding's no-limit marker rather than becoming an invented numeric limit. A three-cell tuple can additionally name a thermal mitigation device within one provider. Contribution is an unnormalised ratio of the zone's total cooling contribution; choosing how much fan or processor cooling to request remains machine policy. References to unknown or disabled providers, cross-zone trips and inverted concrete state ranges are malformed evidence rather than constraints that can be silently dropped.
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

        DocText("Duty-cycle throttling").docHeading(1).tocID("duty-cycle")

        DocText(#"""
        Legacy ACPI processor throttling is distinct evidence, not an extra frequency table. `_TSS` states carry a performance percentage, transition latency and the exact control/status vocabulary of `_PTC`; `_TPC` is the position of the fastest currently usable state, not itself a percentage; `_TSD` says which processors make the duty-cycle decision together. The boot decoder validates the whole machine before writing caller-pinned output, shares only byte-equivalent state tables, and refuses malformed or incomplete evidence. The event table consumes processor `Notify` 0x82 through fixed node, CPU and domain chains. A coordinated domain runs at the lowest valid member ceiling. If firmware says the input changed and the replacement cannot be read, the domain input is invalid rather than silently fresh.
        """#)

        DocText(#"""
        These rows stop at validated evidence and state selection. They do not pretend a duty-cycle write is a frequency operating point, do not synthesize hardware transports for `_PTC`, and do not let one notified processor lift a coordinated domain above a sibling's limit. A machine composition remains responsible for mapping the register description to a real port and for deciding how duty-cycle pressure combines with frequency and thermal policy.
        """#)

        DocText("What the package deliberately does not decide").docHeading(1).tocID("not-policy")

        DocText(#"""
        The package does not invent cooling-device attachments, fan curves or product skin-temperature policy. It validates and represents ACPI/devicetree evidence, derives conservative thermal bands, and exposes composition surfaces for machine policy. ACPI `_SCP` is only a firmware invocation surface after its mode and limit arguments are validated; it is not a hidden platform policy. Product-specific passive cooling coefficients and fan ownership must be explicit composition inputs, not hidden defaults inside the generic registry.
        """#)
    }
}
