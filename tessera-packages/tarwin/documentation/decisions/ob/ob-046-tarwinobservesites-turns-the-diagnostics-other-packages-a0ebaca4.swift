import DocKit

/// DocKit conversion of `OB-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-046 — TarwinObserveSites turns the diagnostics other packages raise into section 35 reports on the kernel log.", path: "tarwin/decisions/ob/ob-046-tarwinobservesites-turns-the-diagnostics-other-packages-a0ebaca4")
enum DecisionOB046TarwinobservesitesTurnsTheDiagnosticsOtherPackagesA0EBACA4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinObserveSites` turns the diagnostics other packages raise into section 35 reports on the kernel log. A `DeviceDiagnostic` for a device without IOMMU coverage or a DMA fault is reported about the IOMMU group with the restart epoch as detail; a driver restart is reported with the cause its `DriverFailure` names; a DMA fault is followed by the `TARWIN-D0002` report whose cause is the fault; a restart with no failure is not reported. `DispatchResult.terminateBadOrigin` is reported as `TARWIN-S0001` about the process, with the address the call came from as detail. A `PanicCause` is reported under its `PanicCode`'s diagnostic with the failure's kernel program counter as subject and the faulting or damaged address as detail.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 35 names the codes and OB-035 the report, but each detecting package states its condition in its own type and none depends on the trace package. Section 35 says a DMA fault restarts the driver and that a restart is reported with cause, so the fault makes both reports. The panic record holds the whole cause; the log entry holds the two words a reader of the log tail needs to find the failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 436, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
