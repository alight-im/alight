import DocKit

/// DocKit conversion of `LD-127` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-127 — Section 7.2 step 3 ends with relocated data sealed read-only, and section 25.3 verifies…", path: "tarwin/decisions/ld/ld-127-section-7-2-step-3-ends-with-relocated-5dadd499")
enum DecisionLD127Section72Step3Ends5DADD499 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 7.2 step 3 ends with relocated data sealed read-only, and section 25.3 verifies each executable page at page-in; the spec does not say in what order the kernel's records and mappings change, nor what a failed page does to pages of the same instance already mapped. In `TarwinLoaderKernel` (`ImageInstance.swift`) the order is fixed in one place over a memory-manager boundary, `ImageInstanceMemory` (`sealData`, `readCodePage`, `publishCodePage`, `discardCodePage`, `withdraw`): `KernelProtectedData.makeExecutable` names the instance `loading`, has the memory manager apply the final page protections with no executable page mapped, and only then marks the record `executable`; a protection plan with a page both writable and executable is refused before anything is named. `codePageFault` checks the record before any storage is read, reads the page into an unpublished frame, proves it, and publishes it; a page that fails marks the instance `invalid` and withdraws every code mapping of that instance from every address space, so a process that already ran earlier pages faults next and ends with `CodeSignatureInvalid`. No frame, unreadable storage and no room to map are `unavailable`, never a signature failure. `prepareProcess` makes a process's entitlement record (LD-126) only when the admission is `admitted` and the instance's record is `executable` under the executable's build identifier.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 7.2 step 3 and 25.3 rule 2 give the end states and are silent on the order between them. The memory manager and the system-call machine are other packages; the order must not be theirs to get wrong. Withdrawing on failure follows from rule 2's "terminate the process": other processes sharing the instance (section 7.2 image sharing) hold the same frames' provenance and must not keep executing an image whose storage no longer proves.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2442, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
