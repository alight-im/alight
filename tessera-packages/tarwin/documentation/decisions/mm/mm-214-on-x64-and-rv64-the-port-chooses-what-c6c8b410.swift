import DocKit

/// DocKit conversion of `MM-214` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-214 — On x64 and rv64 the port chooses what to invalidate for a range and a carrier supplied…", path: "tarwin/decisions/mm/mm-214-on-x64-and-rv64-the-port-chooses-what-c6c8b410")
enum DecisionMM214OnX64AndRv64ThePortC6C8B410 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On x64 and rv64 the port chooses what to invalidate for a range and a carrier supplied by the kernel composition runs it on every CPU that may hold the address space (`X64UserInvalidator` over `X64ShootdownCarrier`, `RvUserInvalidator` over `RvShootdownCarrier`). x64 names the 4 KiB pages of the range when the architecture package accepts them as one shootdown and the whole address space otherwise. rv64 names one page by address and anything larger by address space, since each page fence is a round of every hart. A carrier that cannot complete the page form is asked for the whole address space; one that cannot complete that either ends the address space (`intact` is false).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Neither architecture has a broadcast invalidation in the baseline: completing one needs the per-CPU PCID or ASID records, the remote-call queues and the translation epoch (AX-055, AR-064), which belong to the composition that owns the CPUs. Splitting the decision from the carrying keeps TarwinMMPorts free of per-CPU state and lets the decision be tested against a model of a caching processor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2640, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
