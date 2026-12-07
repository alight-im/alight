import DocKit

/// DocKit conversion of `FZ-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-010 — The hardening harness judges a page-table word by what the processor does with it…", path: "tarwin/decisions/fz/fz-010-the-hardening-harness-judges-a-page-table-word-f8c092ad")
enum DecisionFZ010TheHardeningHarnessJudgesAPageF8C092AD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hardening harness judges a page-table word by what the processor does with it, decoded by the harness from the three entry formats, against a physical memory whose roles the harness assigns (sixteen one-gibibyte regions and one page of another role, so a large mapping can span two roles). Beyond the three section 25.2.1 sentences it requires that a table pointer names protected page-table memory, that the kernel executes only kernel code, that user mode executes only signed-image or sealed-compile pages (section 25.3.1), that page tables and protected records are never mapped writable, and that unmanaged memory is mapped with no authority. Re-entering a `GatedWriter` from inside its own write is not exercised: the type is a value whose `mutating` write holds exclusive access, so a nested call is not expressible without undefined behavior; the nested case is exercised on `UserCopyGate`, whose busy state is shared memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 asks for page-table tampering through the gated writer without saying how an accepted entry is judged; an oracle that reused the kernel's decoder would agree with it by construction (FZ-001). The added properties are the ones without which the three sentences can be bypassed in one more step (a table page outside the gate, a writable alias of a page table).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2412, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
