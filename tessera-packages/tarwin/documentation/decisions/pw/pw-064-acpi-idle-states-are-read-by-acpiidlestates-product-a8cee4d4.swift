import DocKit

/// DocKit conversion of `PW-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-064 — ACPI idle states are read by acpiIdleStates (product TarwinPowerACPI) from the…", path: "tarwin/decisions/pw/pw-064-acpi-idle-states-are-read-by-acpiidlestates-product-a8cee4d4")
enum DecisionPW064AcpiIdleStatesAreReadByA8CEE4D4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI idle states are read by `acpiIdleStates` (product `TarwinPowerACPI`) from the namespace tarwin-device's `AcpiInterpreter` holds, into the same caller-pinned tables as the devicetree decoder. The kernel's CPUs are given as ACPI processor UIDs in the kernel's CPU order; each is matched to the one `Processor` object, or device whose `_HID` is `ACPI0007`, whose own `_UID` is that integer. A kernel CPU with no such object or with two refuses the read; processors the kernel does not run are passed over. CPUs whose states are the same share one slice.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.4 takes firmware tables as a source and §26.1 needs each CPU's idle states; ACPI 6.5 §8.4 ties a processor object to the MADT entry by `_UID`. A `Processor` statement's ProcID is not part of the interpreter's public surface and ACPI 6.0 deprecated the statement, so the UID is the one identifier every processor object has. Matching exactly one object keeps a CPU from being idled by another's table.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1848, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
