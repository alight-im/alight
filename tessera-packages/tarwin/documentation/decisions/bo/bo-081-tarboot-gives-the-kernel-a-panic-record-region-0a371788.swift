import DocKit

/// DocKit conversion of `BO-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-081 — tarboot gives the kernel a panic record region and states where the previous kernel's record is.", path: "tarwin/decisions/bo/bo-081-tarboot-gives-the-kernel-a-panic-record-region-0a371788")
enum DecisionBO081TarbootGivesTheKernelAPanic0A371788 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarboot` gives the kernel a panic record region and states where the previous kernel's record is. The region is the memory-map extent of type `panic record` (Appendix A.1); offset 208 of the boot information block is the region's address when the region survived from the previous boot and its first byte is the commit byte `0xa5`, and zero otherwise. On the raw payload the boot chain names the region: the one child of `/reserved-memory` whose `compatible` holds `tarwin,panic-record`, with a single `reg` of two address and two size cells, whole 4 KiB pages inside a memory bank (`socPanicRecordRegion`, `tarboot/Sources/Tarboot/PanicRecordRegion.swift`). A tree without one boots without a region; a tree with two, a disabled or misshapen one, or one that is not memory stops the payload. On UEFI `tarboot` keeps a 1 MiB region itself (`FirmwareBootServices.reservePanicRecord`): the first loader allocation of every boot claims, at their address, the pages named by the variable `TarwinPanicRecord` (vendor GUID `3c6d2f0e-9a41-4d6b-b7c5-54617277696e`, non-volatile, boot-services access only, eight bytes). When the variable is absent or of another shape, or firmware does not give those pages, `tarboot` claims the bottom of the largest free extent of ordinary RAM above the first MiB, clears it and writes the variable; when firmware refuses the write the pages are released and the machine boots without a region.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 rule 2 has the kernel write its record "to a reserved RAM region preserved across warm reset", section 6.6 and A.1 hand the next kernel "the address of the previous kernel's panic record, if there is one", and IM-021 has the kernel take the first map extent of type `panic record`; nothing said who reserves it, so no kernel `tarboot` started had one. Which memory a SoC keeps across a warm reset is a fact of its boot chain, declared the way the chain declares everything else (BO-051, BO-053); a static `/reserved-memory` node is what such chains already use for memory they keep, and it keeps the region out of every placement by the existing reservation rules. UEFI has no such declaration, so `tarboot` has to find the same pages again: a boot-services-only variable cannot be rewritten after firmware exit, so the address is `tarboot`'s own statement, and claiming before any other allocation keeps this boot's objects off the previous record. Firmware allocates from the top of memory down, so the bottom of the largest free extent is the address likeliest to be free at the next boot. The commit byte is all `tarboot` reads: the rest of a record is the writing train's private format (OB-001), which need not be this `tarboot`'s train, and the first byte written last is what every version of it keeps. A region firmware reused or cleared between boots (memory overwrite requests, a cold start) simply states no record. A fixed address per platform; rejected: no address is free on every machine, and a wrong one is someone else's memory. A runtime-readable variable; rejected: the operating system could point the next boot's loader at any page. Checking the record's CRC in `tarboot`; rejected: it binds the loader to one train's format. Carving a region on a SoC whose chain declares none; rejected: nothing says that memory survives a reset, and a record written there would be reported as kept when it is not.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1768, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
