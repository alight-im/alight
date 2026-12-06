import DocKit

/// Conceptual documentation for ACPI thermal passive-cooling and
/// thermal-relationship evidence.
///
/// This page explains why Tarwin preserves passive constants and
/// relationship tables as firmware evidence, how `_ART` changes active
/// cooling ownership, and where policy authority ends.
@DocPage(title: "ACPI thermal relationships", path: "tarwin/drivers/acpi-thermal-relationships")
enum ACPIThermalRelationships {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    ACPI thermal management is evidence before it is policy. A thermal zone can state passive-cooling processors and equation constants, active trip points, fan relationships and cross-device thermal influence. The Tarwin driver keeps those facts separate instead of collapsing them into an invented platform policy. The kernel or a later power service can then make policy from exact evidence, while the driver remains responsible only for parsing, validation, fan control and re-evaluation.
    """#)

    DocText("Passive cooling evidence").docHeading(1).tocID("passive-evidence")

    DocText(#"""
    `_PSL` names the processor objects used for passive cooling. `_TC1` and `_TC2` are constants of ACPI's passive-cooling equation, `_MTL` is the minimum throttle limit, `_TSP` states the legacy sampling period in tenths of a second and `_TFP` states the preferred fast sampling period in milliseconds. `_TFP` takes precedence when both exist; the driver exposes the effective period in milliseconds without discarding the original field provenance. It does not infer processor objects from names or topology when `_PSL` is absent, and rejects a minimum throttle outside ACPI's percentage range.
    """#)

    DocText(#"""
    This is intentionally not a throttling implementation. The zone driver does not control processor performance itself. It exposes exact passive evidence so the platform performance owner can compute the ACPI formula with the correct sampling period and device set. Claiming a throttling policy inside the zone driver would invent an authority ACPI assigns elsewhere.
    """#)

    DocText("Active relationship tables").docHeading(1).tocID("art")

    DocText(#"""
    `_ART` revision zero contains relationships between a fan source device and a target device. Each relationship carries a percentage weight and ten maximum fan levels, one for `_AC0` through `_AC9`. The ACPI all-ones value means the fan is not engaged by that trip point. Tarwin accepts only revision zero because later revisions have no defined meaning in the implemented specification, and it validates every entry rather than dropping malformed rows. Dropping a row would silently change the platform's cooling policy.
    """#)

    DocText(#"""
    When `_ART` exists, ACPI says it is used in lieu of `_ALx`. The driver therefore does not evaluate `_ALx` for that zone and does not merge the two models. Active-cooling requests become exact percentage caps: below every reached trip point the fan is off; at a reached trip point the strongest applicable maximum is requested; with no temperature evidence the fan is still asked for everything. Percentage-controlled fans round down to a representable step because rounding up would cross the firmware maximum. Opaque fan performance states are ordered along firmware's fan-performance curve, the only calibrated scale those control values provide.
    """#)

    DocText("Thermal relationship tables").docHeading(1).tocID("trt")

    DocText(#"""
    `_TRT` describes how one device's thermal load influences another. Source and target references, influence in tenths of a kelvin per watt and the sampling period in tenths of a second are preserved exactly. `_TZD` zone-device associations and the `_TSN` sensor-device reference are exposed with the same exactness; ACPI explicitly says `_TZD` need not be a complete inventory, so it is association evidence rather than membership proof. The four reserved integer fields are also carried as evidence but never interpreted. The driver does not use these relationships to guess a skin temperature or cross-device power model; that is policy work for a consumer with the necessary device inventory.
    """#)

    DocText("Cooling policy and re-evaluation").docHeading(1).tocID("scp")

    DocText(#"""
    `_SCP` is a firmware control method with three arguments: active or passive mode and acoustic and power limits in ACPI's one-through-five scale. Invalid limits are unrepresentable in the endpoint API, so they are refused before firmware is invoked. The driver does not choose a policy at startup because either mode and any acoustic or power preference would be invented host policy. A caller with platform authority must make that decision.
    """#)

    DocText(#"""
    After a successful `_SCP` write the driver re-reads the trip points, passive evidence and relationship tables. ACPI permits firmware to reassign them when the policy changes, and notification `0x83` causes the same full re-evaluation. As with all Tarwin ACPI evidence, malformed shapes fail closed: a zone with contradictory cooling evidence is not partly trusted.
    """#)
  }
}
