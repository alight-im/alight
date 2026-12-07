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

        Idle entry is not always independent per processor. ACPI `_CSD` declares C-state dependency domains in the same coordination vocabulary as `_PSD` and `_TSD`: software-all means every processor of the domain must request the state before any enters it, software-any means one processor's entry acts for the domain, and hardware-all means each processor enters by itself while hardware resolves the shared state. `acpiIdleDependencyDomains` decodes one exact row per kernel CPU, requiring processors of one domain to agree about it and refusing the whole read before any output write when they do not. A processor without `_CSD` enters idle independently; what a coordination kind constrains in the scheduler's idle selection remains machine composition rather than decoder policy.
        """#)

        DocText(#"""
        Clock-frequency coordination is represented separately from thermal ceilings. Devicetree operating points and performance domains describe what hardware can do; thermal policy decides what the machine may do now; actuators program cluster ceilings. Keeping those layers distinct prevents a firmware table error from becoming an unexamined thermal decision and prevents thermal pressure from rewriting hardware capability.
        """#)

        DocText(#"""
        Consumer clock, reset, interconnect and power-domain references are validated firmware links, not guessed device dependencies. `deviceTreeClocks`, `deviceTreeResets`, `deviceTreeInterconnects` and `deviceTreePowerDomains` resolve every phandle against the provider's `#clock-cells`, `#reset-cells`, `#interconnect-cells` or `#power-domain-cells` width, preserve the exact specifier cells in the immutable tree and keep the consumer's own clock, reset, path or domain names as positions rather than copied strings. Reset decoding does not invent assert, deassert or pulse semantics; those belong to the reset-controller binding and board composition. Interconnect decoding likewise preserves the provider's endpoint cells exactly rather than assuming that every fabric uses one master/slave width or one bandwidth policy. `deviceTreeFirmwareLinkDependencies` then collapses repeated references to unique consumer-to-provider ordering facts. DeviceKit still owns the final mapping from a firmware node to a registry device; the decoder neither invents that mapping nor treats a shared clock, reset or interconnect index as a second dependency.
        """#)

        DocText(#"""
        Operating points can depend on one another. Firmware uses `required-opps` inside an operating-point node to say that another device's table must hold at least the named point while the source point is in use. `deviceTreeOperatingPointDependencies` exposes that graph as fixed evidence: source and target table/node identity, phandles, frequency, hardware-filter, performance-level or interconnect-bandwidth positions, property order and immutable reference-cell offsets all survive. `opp-supported-hw` follows the binding's hierarchy semantics: every level in a subgroup must share a nonzero bit with the machine's masks and any matching subgroup makes the point available, while unrestricted points remain available. Peak and average bandwidth remain separate exact arrays; average bandwidth without peak or with a different path count is malformed firmware evidence. Forward references, disabled endpoints, duplicate target tables and malformed phandles are validated before publication. The graph is not a programming sequence. Machine composition still decides when to raise or lower each interconnect, power domain or device point, but it no longer has to rediscover untrusted OPP phandle arrays in every driver.
        """#)

        DocText(#"""
        Power domains have idle states distinct from CPU idle states. `deviceTreePowerDomainIdleStates` validates the closed `domain-idle-state` nodes, their entry and exit latencies, minimum residencies, optional PSCI parameters and the provider references that name them. The decoder preserves immutable node identity and exact reference order while rejecting unknown or disabled targets and references from nodes that are not power-domain providers. It does not choose a state: the domain controller composition owns idleness estimation, state selection and the actuation that may clock-gate, retain or power-gate the domain.
        """#)

        DocText(#"""
        Boot-time clock configuration is a separate firmware surface from those links. `deviceTreeAssignedClocks` validates `assigned-clocks`, `assigned-clock-parents` and `assigned-clock-rates` against the provider table, preserving variable-width endpoint specifiers and the exact index alignment of the three parallel properties. A zero parent cell remains the binding's explicit no-reparenting marker and a zero rate remains no rate change; neither is confused with an absent property. The decoder is deliberately evidence-only. A clock controller composition decides whether and when to reparent or program hardware, and malformed firmware never leaves a partial assignment table behind.
        """#)

        DocText(#"""
        Links and assignments still do not say what the simplest clocks cost or produce. `deviceTreeBasicClocks` decodes the two rate-complete provider bindings: `fixed-clock` contributes an exact frequency plus optional accuracy and output-name evidence, while `fixed-factor-clock` contributes one validated parent specifier, multiplier and nonzero divider. `deviceTreeResolveBasicClockRates` then resolves the part of the graph that never leaves those bindings. It looks parents up through sorted fixed handle evidence, walks each functional chain once, and publishes one row-ordered answer per clock: exact frequency, disabled, cyclic, externally parented or unrepresentable. Multiplication is full width and division truncates like integer clock-rate accounting; overflow never becomes a wrapped frequency. Resolution of an external parent, cache lifetime, controller registration and actuation still belong to machine composition because those depend on providers outside the fixed/fixed-factor binding family.
        """#)

        DocText(#"""
        GPIO-controlled clocks are control evidence rather than rate arithmetic. `deviceTreeGPIOControlledClocks` validates the closed `gpio-gate-clock` and `gpio-mux-clock` bindings over the same generic clock-provider table: a gate has `enable-gpios` and at most one parent, while a mux has `select-gpios` and exactly two parents. Parent tuples remain variable-width immutable clock specifiers, and the control tuple preserves the GPIO controller's leading cells plus the final polarity flags. The package does not infer an initial line level, select a mux input, enable a gate or derive a rate; those effects belong to the serialized clock-controller composition that owns both GPIO and clock hardware.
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
        ACPI wake evidence is richer and must not be compressed to the inventory's boolean. `acpiDeviceWakeResources` preserves whether `_PRW` names a fixed GPE bit or a bit in a GPE block device, the deepest system sleep state, the ordered power resources wake requires and the separate `_S0W` deepest device state for wake while the system remains in S0. `_S0W` alone never manufactures a `_PRW` row or event route. References inside those packages use AML's own encoded-name semantics, including carets, multi-name paths, upward relative lookup and forward references after table load; they are not dotted textual paths. Every object is validated before fixed output is published, so malformed AML cannot leave half a wake table in kernel composition.
        """#)

        DocText(#"""
        ACPI device power resources are state topology, not merely evidence that a D-state exists. `acpiDevicePowerResources` reads `_PR0` through `_PR3` in exact D-state and firmware-reference order. Even an empty package remains a row because object presence is part of the ACPI vocabulary, while `_PSn` methods stay outside the read-only decoder because executing them would be a device power effect. `acpiDevicePowerSupportResources` adds `_PRE` enumeration rails and the single `_PRR` reset rail without performing enumeration or reset. A power plane uses these lists to retain and order rails; it must never treat the inventory's power-state bitmask as a substitute for the resources behind it.
        """#)

        DocText(#"""
        ACPI's integer device-state objects are constraints rather than a resultant power policy. `acpiDevicePowerStateEvidence` preserves `_S1D` through `_S4D`, `_S0W` through `_S4W`, presence-only `_IRC` and `_DSC` in fixed rows. Validation enforces the defined ranges, wake state depth ordering and `_DSC`'s supported-state and D3cold rules, but the decoder does not choose the action-table result: that choice belongs to the serialized machine power plane, which knows whether wake is required and which devices share rails.
        """#)

        DocText(#"""
        Runtime ACPI control is deliberately separate from that topology read. `_PSC`, `_PS0` through `_PS3`, `_PSE`, `_DSW`, legacy `_PSW`, power-resource `_STA`, `_ON` and `_OFF`, and reset `_RST` are effect or query methods with exact argument and return shapes. The invokers preserve absence as absence, refuse malformed current interfaces rather than silently falling back, and report only that firmware completed a method. One-device serialization and execution ordering remain composition responsibilities; a completed AML method is not evidence that the whole machine reached the requested power state.
        """#)

        DocText(#"""
        Shared-rail accounting is package mechanism because firmware topology plus execution order cannot be rediscovered safely at every call site. `AcpiPowerTopology` indexes immutable `_PRn` rows once, and `acpiPlanPowerTransition` validates a complete serialized batch before writing one ordered list of resource `_ON`, device `_PSn` and resource `_OFF` effects. It powers target-hot resources before the method, releases no-longer-used rails in reverse firmware order, treats duplicate references as one physical rail, and counts final users, target-entry users, unchanged occupants and external holds before a shared rail may go off. D3cold is D3hot control plus power removal rather than a fifth ACPI control method. The planner never evaluates AML or chooses power policy; the machine composition supplies the serialized batch, executes effects through the invokers and commits accounting only as each effect completes.
        """#)

        DocText(#"""
        ACPI system power has the same boundary. Root `_S0` through `_S5` packages supply exact sleep-type bytes, `_TTS` and `_PTS` are validated transition notifications, `_WAK` carries firmware's wake status and effective-state evidence, and `_SWS` is interpreted only in the root GPE scope, the root system-bus scope or an `ACPI0006` GPE block device because the integer's meaning depends on that scope. Generic power code validates and invokes those surfaces but never writes PM1 or hardware-reduced sleep registers. The board or architecture primitive remains the single owner of the point of no return.
        """#)

        DocText("Passive performance depth").docHeading(1).tocID("passive-depth")

        DocText(#"""
        ACPI passive thermal control has two positional bounds, not one. `_PPC` and `_TPC` name the fastest P-state or T-state currently usable, while `_PDL` and `_TDL` name how deeply passive control may reduce performance. Both positions count in the original fastest-first firmware table, so the decoder resolves them through preserved `firmwareIndex` evidence even though usable tables are sorted by frequency or percentage. An absent depth object means the whole table is available; an unevaluable or outside-table position is malformed input, never a stale limit. `AcpiPerformanceControlRange` and `AcpiThrottlingControlRange` expose the joined floor and ceiling. When firmware contradicts itself, the range collapses to the present-capability ceiling because ACPI gives `_PPC` and `_TPC` precedence as the power-limiting answer. Choosing when thermal pressure moves inside that range remains thermal policy.
        """#)

        DocText("Collaborative performance control").docHeading(1).tocID("cppc")

        DocText(#"""
        ACPI collaborative processor performance control is not only a desired-performance register. `_CPC` revisions one through three carry a complete contract: theoretical, sustained and lowest performance; guaranteed and requested bounds; performance-reduction tolerance and feedback timing; reference/delivered counter descriptors; sticky performance-limited evidence; CPPC and autonomous-selection enables; the autonomous activity window and energy-performance preference; and optional frequency reporting. `AcpiCollaborativeControl` preserves that vocabulary exactly. A register-only entry cannot be reinterpreted as a scalar control value, while integer zero remains ACPI's unsupported marker. Register widths are contract evidence: scalar controls are 8…32 bits, feedback and wraparound counters 32/64 bits, the activity window exactly ten bits and energy preference 4…8 bits; minimum and maximum performance are valid only as a pair. Desired Performance may be absent only with integer-one Autonomous Selection Enable, while the separate platform-wide `_OSC` CPPC2 negotiation remains composition evidence. Revision-specific entries are absent rather than zero-filled, because absence is different evidence from a register whose value happens to be zero.
        """#)

        DocText(#"""
        Feedback arithmetic is contract mechanism, not policy. `acpiPerformanceCounterDelta` applies the exact 32- or 64-bit wrapping-counter rule, and `acpiCollaborativeDeliveredPerformance` calculates `reference performance × delivered delta / reference delta` with full-width intermediate arithmetic and representability refusal rather than overflow. `AcpiPerformanceLimitation` exposes desired and minimum excursions only when every reserved bit is zero. The autonomous activity window uses ACPI's ten-bit significand and decimal exponent encoding; decoding is exact and encoding refuses a duration that would have to be rounded. `acpiCollaborativeRequest` inventories every writable control register — desired/minimum/maximum performance, tolerance and timing, enables, activity and energy preference, plus the sticky-limit clear — while scalar autonomous-selection evidence stays evidence rather than a fake port. The package still does not choose sampling cadence, write enables, negotiate CPPC support through `_OSC`, or select autonomous energy policy: those are serialized machine-composition decisions because they depend on the real register ports and platform power policy.
        """#)

        DocText(#"""
        Runtime performance levels are a snapshot, not a collection of independently refreshed fields. Firmware may state highest, nominal, lowest-nonlinear, lowest, guaranteed or reference performance either as integers or as register descriptors; revision three adds lowest and nominal frequencies in the same form. `acpiResolveCollaborativePerformanceLevels` resolves all implemented level evidence through the machine's register-port closure, extracts only each descriptor's bitfield and validates ACPI's mandatory performance ordering. Capacity therefore comes from the same coherent firmware state as guaranteed performance and frequency conversion. When Notify 0x83 or 0x85 reports a change, composition re-evaluates `_CPC` if the object is dynamic and passes the replacement control to `AcpiPerformanceEventTable.refreshCollaborative`. The table keeps no stale valid levels while resolving replacement input: valid snapshots compare atomically for highest/guaranteed movement, and unreadable or inconsistent input clears the processor's CPPC evidence fail closed. Reading a model-specific register, PCC subspace or system-memory descriptor remains machine composition; so do autonomous-control policy and any frequency decision.
        """#)

        DocText(#"""
        Control-method batteries are energy evidence with units and uncertainty, not a ready-made percentage. `acpiBatteryInformation` validates `_BIX` or `_BIF`, requires the mutable `_BST` object and rejects disagreement between the two static forms because they describe the same battery. Exact capacity units, design warning and low values, measurement limits, cycle count, swapping capability and identifying strings survive in fixed output. `acpiBatteryStatus` separately evaluates `_BST` at runtime, preserving unknown DWORD markers and rejecting impossible state bits. Policy may derive percentages or time-to-empty only after joining these words with machine power-source evidence.
        """#)

        DocText(#"""
        ACPI power sources complete the supply half of that evidence. `_PIF` carries redundancy, sharing, rated output and input power plus identity strings; `_PCL` and `_PRL` preserve powered-consumer and redundancy topology; `_PSR` is the mutable online read. `acpiPowerSources` validates those shapes without deciding whether a machine is on battery, and `acpiPowerSourceOnline` refuses values outside ACPI's exact zero/one vocabulary. A power service can then join battery status with supply topology instead of treating “AC present” as a universal truth.
        """#)

        DocText(#"""
        Battery control is separate evidence-bearing runtime firmware work. Charge-time and time-at-rate estimates preserve ACPI's zero, seconds and all-ones encodings rather than promising a countdown; measurement averaging and sampling return exact capability status; maintenance evidence exposes calibration, charge-disable, discharge-on-AC and recalibration words only when their reserved bits and mutual exclusions are valid; peak-power capability, state and threshold programming preserve firmware's threshold type, value and status. Thermal charge throttle and remaining-capacity trip programming are effects, not cached policy. The package validates out-of-contract arguments before touching AML, while the machine battery driver serializes methods and decides when firmware policy may be changed.
        """#)

        DocText(#"""
        Power sources and meters extend that boundary. `_PCS` carries the supply's current output rating, with all ones meaning unavailable rather than zero watts, and `_PST` programs output thresholds while preserving timeout, hardware-error, unsupported-type and unsupported-revision status words. A power meter's `_PMC` is capability and measurement-unit evidence, `_PMD` is the exact metered-device topology, and `_PMM`, `_GAI` and `_GHL` are runtime DWORD reads whose unavailable markers must survive. `_PTP`, `_PAI` and `_SHL` control measurement trip points, averaging and enforced hardware limits with exact status returns. Joining meters to processes, routing notifications and enforcing power policy remain composition responsibilities; the ACPI package proves only that firmware evidence and effect invocations are exact. Wireless Power Calibration follows the same rule for radios: `_WPC` distinguishes proximity power control, interference mitigation and operational-band change, `_WPP` preserves the tenths-of-a-second polling cadence or ACPI's no-poll encoding, and only the defined Notify values map to interference or proximity action families. The machine's radio inventory still decides which participant device acts.
        """#)

        DocText(#"""
        Firmware power-management support does not end at boot decoding. Dynamic ACPI thermal notifications are a concrete example: event-driven zones can replace measurement and threshold evidence after boot. The kernel must route those events by exact namespace node, refuse ambiguous duplicate bindings and invalidate contradictory evidence fail-closed. Similar discipline is required for processor-performance, power-resource and wake-event surfaces as machine compositions bind them.
        """#)

        DocText(#"""
        Hosted clocks and paravirtual time evidence are part of power correctness because suspend, wake alarms, thermal staleness and idle budgets all consume time. Time must be monotonic in kernel evidence even when a host or firmware clock is not trusted for security identity. A wake alarm or stale sample evaluated against the wrong clock domain is a correctness failure, not merely a measurement error.
        """#)
    }
}
