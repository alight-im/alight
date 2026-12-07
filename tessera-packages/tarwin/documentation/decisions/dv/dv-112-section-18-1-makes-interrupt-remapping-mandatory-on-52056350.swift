import DocKit

/// DocKit conversion of `DV-112` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-112 — Section 18.1 makes interrupt remapping mandatory on x64 (\"devices cannot target…", path: "tarwin/decisions/dv/dv-112-section-18-1-makes-interrupt-remapping-mandatory-on-52056350")
enum DecisionDV112Section181MakesInterruptRemapping52056350 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 18.1 makes interrupt remapping mandatory on x64 ("devices cannot target arbitrary vectors") and section 18.2 rule 3 has MSI and MSI-X vectors "remapped by the IOMMU"; neither names the kernel structure. `VtdInterruptRemapping` (`tarwin-device/Sources/TarwinDevice/VtdInterrupts.swift`) is the interrupt-remapping table of one VT-d unit, beside `VtdScalableUnit` and through its invalidation queue. Choices where the sections are silent: (1) the unit must remap for x2APIC destinations (extended interrupt mode), since x2APIC is the section 18.1 controller; a unit without it is refused. (2) The table is a contiguous run of 2 to 65,536 entries the composition allocates; `start` clears all of it (cost: the table, once at boot), so nothing an earlier owner of the memory left can be raised, and it is a cold start only: a unit whose remapping or compatibility-format pass-through firmware left enabled is refused untouched. Compatibility-format requests are never enabled, so with remapping on a device that writes a vector and a CPU of its own choosing is blocked. (3) Every entry verifies its source: one requester (a PCI function, or the identifier DMAR scope gives an I/O APIC or HPET), or a bus range for functions behind a PCI Express to PCI bridge. No unverified entry can be written. (4) An entry is fixed delivery of one vector to one CPU by its x2APIC identifier, edge or level; no logical destination, lowest-priority redirection, NMI/SMI/INIT delivery or posted format is representable, and vectors below 32 are refused. (5) The caller chooses the index (a slot's fixed run of vector objects maps onto a run of indexes), so installing, moving and retiring an entry touch one position and search nothing (benchmark `VtdInterruptTests.testEntryOperationsStayFlatAsTheTableFills`, an empty table against 63,536 live entries). (6) A position is vacant when both words are zero, live when present, and detached (not present, source word kept) while the unit may still cache it; `retire` clears the present word, invalidates that index through the queue and waits, and only then clears the source word, so a failed invalidation leaves the position quarantined and the same call is repeated. `install` requires a vacant position; the unit caches no absent entry (the DMA unit already requires that), so an installed entry is in force at once. (7) `retarget` rewrites the one word that holds vector and destination, so a request sees the old pair or the new, then invalidates the index; this is how a vector follows the driver's threads (rule 3). (8) `message(index:count:)` is the remappable-format message with a subhandle and data zero: MSI-X entries and I/O APIC pins use one entry each, and a multiple-message MSI capability, which adds its message number to the data, reaches `index + n`, needing a power-of-two block of at most 32 consecutive entries. (9) A blocked interrupt arrives through the unit's fault records as before; `VtdFault.interruptIndex` tells it from a blocked DMA request. An interrupt the unit forwarded before a retirement completed may still be pending at its CPU; waiting that out is the vector teardown of the `DeviceInterruptHardware` implementation. Verified against an independent model of the unit's interrupt request handling with an entry cache (`VtdInterruptTests`). AMD-Vi's device-table interrupt tables are DV-113. Not done here: the RISC-V IOMMU's MSI page tables, and the x64 `DeviceInterruptHardware` that allocates vectors and calls this.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2659, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
