import DocKit

/// Energy attribution, idle-state selection, clocks and firmware power interfaces.
@DocPage(title: "Energy, clocks and firmware power", path: "tarwin/power/energy-clocks")
enum EnergyClocksGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Power management is complete only when the kernel can explain what work consumed energy, how idle time was entered and which clocks or firmware interfaces carried the transition. Tarwin keeps those mechanisms inspectable and bounded rather than folding them into suspend side effects.
        """#)

        DocText("Energy attribution").docHeading(1).tocID("energy")

        DocText(#"""
        Process-energy accounting starts from scheduler CPU-time evidence and machine energy-model coefficients. Work performed for a process is attributed to that process; unmodelled work is explicit rather than silently distributed. Export walks live accounting objects and preserves gaps, because missing counter coverage is materially different from zero energy. Handles are generationed and owner checks prevent one process from rewriting another process's attribution.
        """#)

        DocText(#"""
        Energy accounting is intentionally incremental. It does not retain an unbounded process history in order to answer a query, and settlement does not scan empty capacity. This is why fixed caller-pinned tables and intrusive live-object iteration are architectural requirements, not implementation taste.
        """#)

        DocText("Idle and clocks").docHeading(1).tocID("idle-clocks")

        DocText(#"""
        CPU idle-state evidence comes from devicetree or ACPI. The decoder validates entry latency, exit latency, residency and power before the idle selector may use a state. Selection chooses the deepest state that satisfies the available idle budget and wake latency constraint. Control handoff remains machine-specific: PSCI, ACPI or platform registers are composition inputs. The generic selector only proves that the chosen state is represented evidence.
        """#)

        DocText(#"""
        Clock-frequency coordination is represented separately from thermal ceilings. Devicetree operating points and performance domains describe what hardware can do; thermal policy decides what the machine may do now; actuators program cluster ceilings. Keeping those layers distinct prevents a firmware table error from becoming an unexamined thermal decision and prevents thermal pressure from rewriting hardware capability.
        """#)

        DocText(#"""
        Consumer clock and power-domain references are validated firmware links, not guessed device dependencies. `deviceTreeClocks` and `deviceTreePowerDomains` resolve every phandle against the provider's `#clock-cells` or `#power-domain-cells` width, preserve the exact specifier cells in the immutable tree and keep the consumer's own clock or domain names as positions rather than copied strings. `deviceTreeFirmwareLinkDependencies` then collapses repeated references to unique consumer-to-provider ordering facts. DeviceKit still owns the final mapping from a firmware node to a registry device; the decoder neither invents that mapping nor treats a shared clock index as a second dependency.
        """#)

        DocText(#"""
        Boot-time clock configuration is a separate firmware surface from those links. `deviceTreeAssignedClocks` validates `assigned-clocks`, `assigned-clock-parents` and `assigned-clock-rates` against the provider table, preserving variable-width endpoint specifiers and the exact index alignment of the three parallel properties. A zero parent cell remains the binding's explicit no-reparenting marker and a zero rate remains no rate change; neither is confused with an absent property. The decoder is deliberately evidence-only. A clock controller composition decides whether and when to reparent or program hardware, and malformed firmware never leaves a partial assignment table behind.
        """#)

        DocText(#"""
        Regulator supplies use a different devicetree shape and are decoded differently. Every `<supply>-supply` property of an enabled consumer is one single-phandle link; the prefix is the exact supply position, not a semantic request the kernel may reinterpret. `deviceTreeRegulators` accepts a target as regulator evidence even when the rail node has no optional regulator properties, because simple fixed rails can be identified by being referenced, while unrelated phandle nodes stay outside the regulator namespace. A regulator's own `vin-supply` is part of the same graph, so dependency projection orders a rail behind the rail feeding it as well as a device behind its supply.
        """#)

        DocText(#"""
        Supply ordering is only half of regulator evidence. `deviceTreeRegulatorConstraints` validates the operating envelope a rail exposes: voltage and current ranges, offset, input-current limit, uncaptured load, power budget, maximum voltage step, active discharge, ramp and settling times, mode permissions, boot flags and the exact protection/error/warning limit families. Zero and one in those protection cells remain distinct firmware commands rather than being collapsed into absence. `deviceTreeRegulatorSuspendStates` carries standby, mem and disk on/off, voltage and mode requests without inventing a default voltage, while `deviceTreeRegulatorCouplings` validates reciprocal coupled-rail linkage, cardinality and matching positive spreads in fixed sorted scratch. These are facts rather than policy. A regulator driver or board composition still decides whether a requested voltage transition is legal for the physical controller, joins coupling rows with supply ordering to enforce the no-coupled-supplier rule, and treats malformed or contradictory tables as untrusted firmware evidence.
        """#)

        DocText("Firmware interfaces").docHeading(1).tocID("firmware")

        DocText(#"""
        ACPI supplies system power states, sleep-button and wake evidence, thermal methods, processor objects and device power resources. Devicetree supplies power domains, idle states, operating points and wake-source properties. Both are untrusted input. Whole-table validation, exact type checks, range checks and bounded output scratch are required before kernel state is changed.
        """#)

        DocText(#"""
        Devicetree wake capability is exact node evidence, not wake routing. `deviceTreeWakeSources` validates that `wakeup-source` is an unrepeated empty boolean and reports the immutable node identity, phandle and enabled bit in tree order. A disabled node remains distinct from absent firmware capability. The property does not name an interrupt, GPIO or packet filter, so board composition must join it with DeviceKit's device and interrupt inventory before a source can be armed.
        """#)

        DocText(#"""
        ACPI wake evidence is richer and must not be compressed to the inventory's boolean. `acpiDeviceWakeResources` preserves whether `_PRW` names a fixed GPE bit or a bit in a GPE block device, the deepest system sleep state, the ordered power resources wake requires and the separate `_S0W` deepest device state for wake while the system remains in S0. `_S0W` alone never manufactures a `_PRW` row or event route. Every object is validated before fixed output is published, so malformed AML cannot leave half a wake table in kernel composition.
        """#)

        DocText(#"""
        ACPI device power resources are state topology, not merely evidence that a D-state exists. `acpiDevicePowerResources` reads `_PR0` through `_PR3` in exact D-state and firmware-reference order. Even an empty package remains a row because object presence is part of the ACPI vocabulary, while `_PSn` methods stay outside the read-only decoder because executing them would be a device power effect. A power plane uses these lists to retain and order rails; it must never treat the inventory's power-state bitmask as a substitute for the resources behind it.
        """#)

        DocText(#"""
        Control-method batteries are energy evidence with units and uncertainty, not a ready-made percentage. `acpiBatteryInformation` validates `_BIX` or `_BIF`, requires the mutable `_BST` object and rejects disagreement between the two static forms because they describe the same battery. Exact capacity units, design warning and low values, measurement limits, cycle count, swapping capability and identifying strings survive in fixed output. `acpiBatteryStatus` separately evaluates `_BST` at runtime, preserving unknown DWORD markers and rejecting impossible state bits. Policy may derive percentages or time-to-empty only after joining these words with machine power-source evidence.
        """#)

        DocText(#"""
        ACPI power sources complete the supply half of that evidence. `_PIF` carries redundancy, sharing, rated output and input power plus identity strings; `_PCL` and `_PRL` preserve powered-consumer and redundancy topology; `_PSR` is the mutable online read. `acpiPowerSources` validates those shapes without deciding whether a machine is on battery, and `acpiPowerSourceOnline` refuses values outside ACPI's exact zero/one vocabulary. A power service can then join battery status with supply topology instead of treating “AC present” as a universal truth.
        """#)

        DocText(#"""
        Firmware power-management support does not end at boot decoding. Dynamic ACPI thermal notifications are a concrete example: event-driven zones can replace measurement and threshold evidence after boot. The kernel must route those events by exact namespace node, refuse ambiguous duplicate bindings and invalidate contradictory evidence fail-closed. Similar discipline is required for processor-performance, power-resource and wake-event surfaces as machine compositions bind them.
        """#)

        DocText(#"""
        Hosted clocks and paravirtual time evidence are part of power correctness because suspend, wake alarms, thermal staleness and idle budgets all consume time. Time must be monotonic in kernel evidence even when a host or firmware clock is not trusted for security identity. A wake alarm or stale sample evaluated against the wrong clock domain is a correctness failure, not merely a measurement error.
        """#)
    }
}
