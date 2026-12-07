import DocKit

/// DocKit conversion of `AH-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-057 — The hosted platform's firmware error store (FirmwareErrorStore.swift) is an ACPI ERST…", path: "tarwin/decisions/ah/ah-057-the-hosted-platform-s-firmware-error-store-3768cb12")
enum DecisionAH057TheHostedPlatformSFirmwareError3768CB12 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted platform's firmware error store (`FirmwareErrorStore.swift`) is an ACPI ERST with three registers: an action register (4 bytes), a value register (8 bytes) and a status register (4 bytes: bit 0 busy, bits 8 to 15 the command status), so the table's busy and status instructions read fields of one register with a bit offset and a mask. A parameter is the value register written, then the action; a query is the action, then the value register read; EXECUTE_OPERATION takes effect only with the value the table's own instruction writes first. The store exists only after `HostedResetDomain.installErrorStore`. An operation is taken whole at EXECUTE_OPERATION (a write's record is copied from the address range then) and carried out when `operationMicroseconds` of the machine's counter have passed; until then the store is busy, every register write is lost and counted, and a reset drops the operation without storing anything. A reset clears the registers and the place GET_RECORD_IDENTIFIER stands at; a cold reset also zeroes the address range; a soft reboot touches nothing. A write under an identifier the store holds replaces that record in place. GET_RECORD_IDENTIFIER names records in the order they were first written and wraps; it moves on after a successful read, or on each query when the store is made with `advancesOnQuery`. A read with identifier 0 reads the record GET_RECORD_IDENTIFIER stands at. A record is accepted when it begins `CPER`, its length field is at least 128 bytes and inside the address range from the record offset, and its identifier is neither 0 nor all ones.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 rule 2 sends the panic record to the firmware's persistent error store "where one exists" and says nothing of the store. ACPI 6.5 section 18.5 fixes the actions and instructions but leaves the registers, the timing and the order GET_RECORD_IDENTIFIER walks to each firmware, and firmware in the field differs on the last (the specification's text moves on after a read; QEMU's device moves on at each query), so both are offered. Bit fields of one status register are what makes a kernel's interpreter honour an entry's bit offset and mask rather than read whole registers. Taking the operation at EXECUTE_OPERATION and committing it only after the firmware's time is what makes the two kernel errors the panic path can make observable: resetting before the store is done, which loses the record, and issuing actions without the busy wait, which the firmware ignores.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2065, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
