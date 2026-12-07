import DocKit

/// DocKit conversion of `HV-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-027 — X64ApicBus allocates nothing: it is a view over one block of storage the machine object…", path: "tarwin/decisions/hv/hv-027-x64apicbus-allocates-nothing-it-is-a-view-over-e430dd06")
enum DecisionHV027X64apicbusAllocatesNothingItIsAE430DD06 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `X64ApicBus` allocates nothing: it is a view over one block of storage the machine object supplies at creation (`storageBytes(cpus:)`, `storageAlignment`; one APIC with its startup state per vCPU, then the CPU indices in identifier order) and keeps until every vCPU has stopped. A copy of the bus names the same machine. Creation sorts the indices in place by heap sort and refuses equal neighbours, more than 512 CPUs (the §23.3 vCPU bound), short storage and misaligned storage.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel profile compiles every module with `-no-allocations`, and the bus's Swift arrays were the only thing that kept `TarwinHV` and `TarwinHVCalls` out of the linked kernel on all three architectures. A fixed 512-entry inline table would put about a hundred kilobytes in every value that holds a bus, on a kernel stack whenever one is moved; caller-owned storage costs what the machine has CPUs and follows `GuestRadixTables`, whose arena is the caller's too. Sorting in place keeps creation at n log n for any numbering and makes the duplicate check a pass over neighbours instead of a comparison of every pair.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1577, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
