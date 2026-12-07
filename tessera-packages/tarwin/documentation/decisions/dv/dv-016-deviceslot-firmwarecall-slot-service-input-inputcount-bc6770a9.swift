import DocKit

/// DocKit conversion of `DV-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-016 — DeviceSlot.firmwareCall(slot, service, input, inputCount, output, outputCapacity)…", path: "tarwin/decisions/dv/dv-016-deviceslot-firmwarecall-slot-service-input-inputcount-bc6770a9")
enum DecisionDV016DeviceslotFirmwarecallSlotServiceInputInputcountBC6770A9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceSlot.firmwareCall(slot, service, input, inputCount, output, outputCapacity)` mediates firmware services only through trusted enumeration's per-device table: the driver names a service by table index, arguments are scalar `UInt64` words with exact declared arity in each direction (at most 16 words), and memory-carrying firmware contracts are never mediatable because the scalar wire cannot translate addresses into the device's IOMMU domain. The kernel invokes the platform primitive once and never retries; `uncertain` is a definite distinct error because idempotency is not kernel evidence. Outputs are written only on definite completion, power and reset methods the kernel serializes are excluded from mediated tables, and a wrong-count platform answer is a fault that writes nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 names firmware services for the device (ACPI methods, SCMI messages) without a wire contract or mediation rule. A driver supplying method names, memory references or partial argument lists could reach other devices' firmware objects or escape the IOMMU, so enumeration-bound scalar exact-arity mediation is the narrowest safe reading; kernel-side retry of a possibly non-idempotent firmware operation could repeat side effects the caller never asked for.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1124, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
