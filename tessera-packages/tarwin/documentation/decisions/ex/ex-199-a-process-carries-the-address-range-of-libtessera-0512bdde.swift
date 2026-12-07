import DocKit

/// DocKit conversion of `EX-199` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-199 — A process carries the address range of LibTessera's executable code from its image to…", path: "tarwin/decisions/ex/ex-199-a-process-carries-the-address-range-of-libtessera-0512bdde")
enum DecisionEX199AProcessCarriesTheAddressRange0512BDDE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A process carries the address range of LibTessera's executable code from its image to its trap entry through the call layer itself: `ProcessImage.systemCallRange` is what the machine's loader recorded (`ImageLoadRegistration.systemCallRange`), `Process.create` stores it in the process's `ProcessCallState` beside the identity, written once before any handle names the process, and the composition's trap entry passes it to `dispatchCall` as `libraryCode` on every system-call trap of a thread of the process. A process whose image recorded no range keeps nil, which the trap entry treats as an empty range, so no system-call instruction of such a process passes the origin check.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §10.1 makes the range per process — "the loader records the address range of LibTessera's code in each process" — and ends any process whose system-call instruction is outside it. The dispatcher already enforces a supplied range, but the image had no field for it, so a composition would have had to keep its own side table from `prepareProcess` to the trap entry, duplicating what the process record already is. Storing it with the process keeps the range exact across thread migration and process lookup, costs two words of pinned state per process and nothing per system call beyond the comparison the dispatcher already makes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3012, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
