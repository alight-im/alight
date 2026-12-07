import DocKit

/// DocKit conversion of `DV-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-087 — An ACPI method is exposed to DeviceSlot.firmwareCall through…", path: "tarwin/decisions/dv/dv-087-an-acpi-method-is-exposed-to-deviceslot-firmwarecall-469a0f10")
enum DecisionDV087AnAcpiMethodIsExposedTo469A0F10 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An ACPI method is exposed to `DeviceSlot.firmwareCall` through `AcpiInterpreter.firmwareService`: the scalar input words become Integer arguments, an Integer result is one output word, a Package of Integers is that many words up to the firmware-call limit of DV-016, and a method that returns nothing completes with no words. A missing method or an unsupported operation is reported unsupported; any other failure after the method started is uncertain, because it may already have written hardware; a result of any other shape, or an argument count the method does not declare, is a fault.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §19.2 gives drivers firmware calls and DeviceKit.md describes the scalar firmware-service contract, but neither says how AML's typed values map onto it. Integers and flat packages of integers cover the device methods drivers call (`_DSM` function results, power and reset methods); admitting buffers or nested packages would need a second marshalling format across the driver boundary. Distinguishing uncertain from unsupported preserves the existing rule that a driver may retry only what provably had no effect.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2358, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
