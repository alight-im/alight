import DocKit

/// DocKit conversion of `PD-121` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-121 — ACPI _PRW is published as power.wakeSleepState plus the ACPI-specific facts…", path: "tarwin/decisions/pd/pd-121-acpi-prw-is-published-as-power-wakesleepstate-plus-6f2b50da")
enum DecisionPD121AcpiPrwIsPublishedAsPower6F2B50DA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI `_PRW` is published as `power.wakeSleepState` plus the ACPI-specific facts `acpi.wakeGpe`, optional `acpi.wakeGpeBlock` and optional `acpi.wakePowerResources` (namespace paths). The integer form has no block property; the package form carries the referenced GPE block device. Every power-resource element must reference a power-resource object. A malformed package is a platform diagnostic and produces no detail properties, while `power.wakeCapable` still records that firmware declared wake capability or a wake interrupt.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md section 16.4 requires drivers and the power service to decide which wake events are armed for each sleep, but ACPI alone knows which system sleep state a device says it can wake from and which GPE and power resources implement that wake. The registry is the hardware-fact boundary of Tarwin.md section 19.1, so enumeration must carry those facts rather than collapsing `_PRW` to a boolean. The property split keeps the generic sleep state independent of ACPI while retaining ACPI-specific routing facts under `acpi.*`; malformed firmware is reported rather than interpreted into a wake configuration that was never declared. `EnumerationTests` covers the integer form, the block-plus-power-resource form and malformed input.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2730, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
