import DocKit

/// DocKit conversion of `LD-136` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-136 — Section 7.2 step 3 orders a load (map, relocate, final protections) and sections 7.4…", path: "tarwin/decisions/ld/ld-136-section-7-2-step-3-orders-a-load-54fc25e4")
enum DecisionLD136Section72Step3Orders54FC25E4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 7.2 step 3 orders a load (map, relocate, final protections) and sections 7.4 and 25.3 make an instance's code one sealed object named by one protected record, but the spec does not say how a second process joins an instance that is already executable, what a load that stops part-way leaves, or what the binding installers write when the image's bytes live in memory objects instead of one loader-filled buffer. `TarwinLoaderMemory` (`ImageInstanceLoad.swift`) fixes one order, `KernelProtectedData.loadProcess`: the instance's template exists, the process gets its clone, the loader's writes are made, the process is attached to the code, and the data takes its final protections. The first process goes through `makeExecutable` (record named, data sealed, record marked executable); a later process finds the record in the instance's pinned `ImageInstanceRecord` and only seals its own data, so the shared code object and the record are not touched and the instance has one record however many processes hold it. An instance whose record no longer permits execution is refused to new processes (`instanceInvalid`) until its last process has unloaded it. Any failure undoes this process's steps in reverse, and when no process then holds the instance its record, code object and template go too; `unloadProcess` is the same undo after success. The loader core gains `bindPlainImageInPlace` and `bindArmImageInPlace`: the full installers without the PT_LOAD copy, for the staging buffer of `ImageInstanceData.write`, which already holds the writable file-backed bytes. Every check, the protection plan and the registration are shared with the full installers through one private function each.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        One function owning the order and the undo means no composition can seal before writing, mark executable before sealing, or leak a clone, attachment or record on a failed launch. Re-running `makeExecutable` for a later process would name a second record for the same instance and withdraw nothing useful; sharing the record is what makes invalidation (25.3 rule 2) reach every process. The full installers zero and fill the whole reservation, which in the staging buffer would leave code and read-only bytes behind after `write` erases only what it loaded.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2616, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
