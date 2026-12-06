import DocKit

/// Conceptual documentation for exact ACPI thermal-zone temperature
/// evidence and fan-interface admission.
///
/// This page explains how Tarwin interprets relative thermal-zone
/// temperatures without losing their provenance, why fan control is an
/// all-or-nothing ACPI interface, and how malformed revisioned firmware
/// evidence is treated.
@DocPage(title: "ACPI thermal evidence", path: "tarwin/drivers/acpi-thermal-evidence")
enum ACPIThermalEvidence {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    ACPI thermal firmware speaks in small pieces of evidence whose units and authority differ. A Tarwin thermal driver does not treat every integer as an absolute temperature or every present control method as permission to control hardware. It first establishes the temperature scale, converts readings exactly into Tarwin's millidegree-Celsius representation, and separately decides whether ACPI's complete fan-control interface exists.
    """#)

    DocText("Relative temperatures").docHeading(1).tocID("relative-temperatures")

    DocText(#"""
    `_RTV` is evaluated before any temperature interface. When it is zero or absent, `_TMP` and the trip points are absolute tenths of a kelvin. When it is nonzero, ACPI defines those interfaces as offsets below the zone's critical cooling zero point. `_CRT` supplies that reference; without it a relative zone has no meaningful scale and is not partly trusted. Offsets are unsigned tenths of a degree below that point: zero means exactly critical and ACPI gives the interface no above-critical representation. The public reading remains absolute millidegrees Celsius, while `relativeTemperatures` preserves the evidence's provenance for audit and policy consumers.
    """#)

    DocText(#"""
    `_STR` is a zone name, not an identifier. The driver preserves it as exact UTF-8 evidence after removing the namespace string terminator. Invalid bytes are malformed firmware evidence rather than replacement text, because substitution would invent a name firmware did not supply.
    """#)

    DocText("Fan-interface admission").docHeading(1).tocID("fan-interface")

    DocText(#"""
    ACPI's advanced fan interface is all of `_FIF`, `_FPS`, `_FSL` and `_FST`. If any member is absent the fan falls back to ACPI 1.0 power control even when `_FSL` happens to exist. This is an authority boundary: a partial interface does not prove that arbitrary writes to `_FSL` are safe or meaningful. Revision-zero `_FIF` and `_FPS` shapes are exact. Duplicate or reserved performance-state trip points, out-of-range fine-control percentages and impossible fine-control step sizes fail closed.
    """#)

    DocText(#"""
    Once advanced control is admitted, `_FSL` level zero means off whether or not firmware included a zero-valued performance state. Fine-grained percentages remain percentages; opaque control values remain opaque and are ordered only along the firmware performance curve. `_ART` percentage maxima are therefore never rounded upward. Fan notification `0x80` is the only notification with meaning for a fan device and is the only one that costs a status evaluation.
    """#)

    DocText("Policy boundary").docHeading(1).tocID("policy-boundary")

    DocText(#"""
    The driver supplies readings, cooling requests and fan actuation. It does not invent platform thermal policy. Passive processor throttling belongs to the performance owner, cooling-mode selection belongs to the power service, and critical or hot thermal action belongs to the kernel's thermal policy. Exact conversion and strict admission keep those policy authorities from making decisions on silently reshaped firmware evidence.
    """#)
  }
}
