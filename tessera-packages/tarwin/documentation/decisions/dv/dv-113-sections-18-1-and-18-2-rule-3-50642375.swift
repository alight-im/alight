import DocKit

/// DocKit conversion of `DV-113` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "DV-113 — Sections 18.1 and 18.2 rule 3 apply to AMD machines as to Intel ones (DV-112) and name no kernel structure.", path: "tarwin/decisions/dv/dv-113-sections-18-1-and-18-2-rule-3-50642375")
enum DecisionDV113Sections181And18250642375 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Sections 18.1 and 18.2 rule 3 apply to AMD machines as to Intel ones (DV-112) and name no kernel structure. `AmdViInterruptTable` (`tarwin-device/Sources/TarwinDevice/AmdViInterrupts.swift`) is the interrupt table of one device-table index of an `AmdViUnit`. Choices where the sections are silent: (1) `AmdViUnit.start` writes every device entry's interrupt word as valid with fixed and arbitrated requests aborted and INIT, external-interrupt, NMI and LINT requests not passed, so from the cold start no device raises anything until a table is attached; before this change the word was zero, which the unit forwards unchecked. (2) Tables hold 128-bit entries with 32-bit destinations, the only format that reaches every x2APIC identifier (x2APIC is the section 18.1 controller); `start` turns both on when the unit reports them (`interruptRemapping`), and a unit without them gets no table and its devices stay blocked. (3) The table is per device, so the unit itself checks the source and an entry carries none; a device named by a firmware alias shares the table of the index it is bound under. (4) A table is a contiguous page-aligned run of 1 to 512 positions the composition allocates: a request's position is its message data's low bits, and the unit reads data bits 8 to 10 as the kind of interrupt, so positions from 512 up would be requests of another kind. (5) `attach` requires the blocked word, clears the table (cost: the table), publishes the word and invalidates the device entry and the device's cached table entries; `detach` writes the blocked word back and invalidates the same, after which the memory is the caller's. Both are repeated after a failure and change nothing more. (6) An entry is fixed delivery of one vector to one CPU by its x2APIC identifier; no logical destination, arbitration, guest mode or suppressed fault is representable and vectors below 32 are refused. Trigger mode is not in the entry: an I/O APIC pin keeps its own. (7) Vector and destination span both words of an entry, so entries are stored through `AmdViInterruptMemory.publishEntry`, one atomic 16-byte store (`cmpxchg16b`, present on every processor with such a unit); `retarget` is that one store and then an invalidation, so a request sees the old pair or the new, never a mix. (8) The unit may cache an absent entry, so `install` also invalidates the device's cached entries (one command and a wait) and the entry is in force only when it returns true; this differs from VT-d, where the unit must not cache absent entries. (9) `retire` clears the valid word and keeps the vector as the mark of an owned position, invalidates, then clears the rest; a failed invalidation leaves the position quarantined (`detached`) and the same call is repeated. (10) `message(index:count:)` is the fixed interrupt address with the position as data; a multiple-message MSI capability replaces the data's low bits with its message number, so its block starts at a multiple of its power-of-two size, at most 32. (11) A blocked request is the unit's page-fault event with the interrupt flag, reported as `AmdViFault.interrupt`; the event does not name the position. Positions are the caller's, so no operation searches the table (benchmark `AmdViInterruptTests.testEntryOperationsStayFlatAsTheTableFills`). Verified against an independent model of the unit's interrupt request handling with cached device entries and table entries (`AmdViInterruptTests`); the bit layouts have not run on a physical or emulated unit. Not done here: guest (posted) interrupt delivery, the unit's own event interrupt, the RISC-V IOMMU's MSI page tables, and the x64 `DeviceInterruptHardware` that allocates vectors and calls this.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2660, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
