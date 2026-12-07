import DocKit

/// DocKit conversion of `DV-092` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-092 — Firmware interpretation is its own module, TarwinFirmware, in the tarwin-device…", path: "tarwin/decisions/dv/dv-092-firmware-interpretation-is-its-own-module-tarwinfirmware-ce935515")
enum DecisionDV092FirmwareInterpretationIsItsOwnModuleCE935515 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Firmware interpretation is its own module, `TarwinFirmware`, in the `tarwin-device` package: the AML interpreter and its `_CRS`/`_PRT` decoding (DV-085, DV-086, DV-090) and the flattened-device-tree inventory and interrupt decoding (DV-018, DV-058). It depends on `TarwinDevice`, never the reverse; the firmware-call boundary between them is `FirmwareInvocation` with at most 16 scalar words. `TarwinFirmware` is the one part of device access that uses allocating Swift containers, and it is not yet in the allocation-disabled gate; it runs only at boot enumeration, on hot-plug notification and in mediated firmware calls, all sleepable. Recording replay moved to `TarwinDeviceSimulation`, since only the simulated device consumes a recording.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 19.1 and 19.2 require ACPI and device-tree enumeration and firmware calls but say nothing about module boundaries. AML objects (buffers, strings, packages, references) have firmware-chosen sizes and lifetimes, bounded by DV-086 but not fixed, so the interpreter needs real allocation through the section 14.1 entry points; keeping it apart lets everything on a driver's call path be held to the no-allocation rule now instead of waiting on the interpreter. Moving it onto kcore's allocation-context collections, so that it too passes the gate, is open work and is listed as a gap in the audit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2402, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
