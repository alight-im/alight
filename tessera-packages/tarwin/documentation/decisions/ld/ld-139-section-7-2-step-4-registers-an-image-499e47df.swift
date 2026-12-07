import DocKit

/// DocKit conversion of `LD-139` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-139 — Section 7.2 step 4 registers an image's trap-site table and unwind tables with the…", path: "tarwin/decisions/ld/ld-139-section-7-2-step-4-registers-an-image-499e47df")
enum DecisionLD139Section72Step4Registers499E47DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 7.2 step 4 registers an image's trap-site table and unwind tables with the process, but the spec does not say what the process keeps or what the trap path asks of it. `ProcessImageTables` (`tarwin-loader/Sources/TarwinLoader/ProcessImageTables.swift`) fixes it. A process has one table over records the kernel pins for it, sorted by address; `register` takes the `ImageLoadRegistration` a binding installer returned and the `ImagePlacementReservation` the image was bound at, and keeps the trap-site table (read in place from the image's signed bytes), the unwind index, frame and LSDA sections at their final addresses, the `.tirgpu` entry count and, for LibTessera, the system-call interval. It refuses a reservation that shares an address with a registered image, a section that is not inside the reservation, and a system-call interval when the process has one or when it is not inside the registering image (section 10.1 makes the interval singular); a refusal changes nothing. `trapCode(at:)` finds the image a program counter lies in and looks the offset up in its table (`ImageTrapCursor.code(at:)`): the answer is the code of a `tirTrap` exception, and nil means the fault is not a TIR trap. The site is the address of the trap instruction on all three ISAs, which is what the table's validation checks. `unwindTables(containing:)` returns the image's range and sections. `withdraw` takes the handle `register` returned, once; a handle carries a serial, so a stale one does not withdraw a later image at the same address. Order for a kernel: register after `loadBoundProcess` or `launchExecutable` succeeded and before a thread can run the image; withdraw before `unloadProcess` and before the instance's hold is released, since a record borrows the image's bytes. The table has no lock: it runs under the process's exclusion for its images.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Both searches are binary (images by address, sites by offset), so a trap costs the same in a process with thousands of images or an image with hundreds of thousands of sites (benchmark `testTrapSiteLookupIsLogarithmicInImagesAndSites`); registration moves at most the process's own records, once per load. Reading the table in place avoids a per-process copy of shared read-only bytes.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocMarkdown(#"""
        Section 7.2 step 4 names the registration, and sections 10.1 and 11.4 its two readers; the spec gives no structure or operation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2635, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
