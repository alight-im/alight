import DocKit

/// DocKit conversion of `OB-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-048 — The firmware's persistent error store of section 28.4 rule 2 is, on ACPI machines, the…", path: "tarwin/decisions/ob/ob-048-the-firmware-s-persistent-error-store-of-section-27c0401d")
enum DecisionOB048TheFirmwareSPersistentErrorStore27C0401D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The firmware's persistent error store of section 28.4 rule 2 is, on ACPI machines, the Error Record Serialization Table (`ErstStore`, ACPI 6.5 section 18.5). The composition supplies the table, register and physical-memory access and a calibrated delay (`ErstPlatform`); a machine without an ERST, with one that is malformed or lacks a record action, or whose error log address range is itself the nonvolatile store, has no firmware store and the panic stays in RAM only. The panic record is the one section of a UEFI common platform error record (fatal severity, this kernel's creator, notification and section identifiers), stored under one fixed record identifier, so a panic before the last was collected replaces it as it does in the reserved RAM region. Firmware is not trusted to terminate: one action runs a bounded number of instructions, one operation waits for the firmware's own reported time, at least a floor and never past a ceiling, and END is run whatever happened. The comparison, stall, add and jump instructions take their operand from the interpreter's value register and the reported operation time is read as milliseconds, both as Linux's interpreter does. At the next boot `collectFirmwarePanic` examines a bounded number of records, hands a valid panic record to the logger's archive and then clears it, clears a record of this kernel that is not a valid panic record, and leaves other creators' records alone; the archive key must be idempotent because the same panic is also in the reserved RAM region and a reset may fall between archiving and clearing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 names the firmware store without saying what it is or how a record is framed there. ERST is the store ACPI firmware provides and the one tools already read; a CPER wrapper lets firmware and other operating systems skip a record that is not theirs and lets this kernel recognise its own. A fixed identifier keeps a panic loop from filling a store nothing else would ever empty. ACPI's text and shipping firmware disagree on instruction operands and on the unit of the timing field; firmware is tested against Linux, and the longer reading of the unit only matters when the firmware is late. The bounds exist because this runs on the panic path of a stopped machine, where a firmware loop would keep the machine from resetting.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 438, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
