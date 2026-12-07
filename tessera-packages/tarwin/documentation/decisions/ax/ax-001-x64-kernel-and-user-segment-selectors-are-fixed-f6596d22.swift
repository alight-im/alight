import DocKit

/// DocKit conversion of `AX-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-001 — x64 kernel and user segment selectors are fixed as kernel code 0x08, kernel data 0x10…", path: "tarwin/decisions/ax/ax-001-x64-kernel-and-user-segment-selectors-are-fixed-f6596d22")
enum DecisionAX001X64KernelAndUserSegmentSelectorsF6596D22 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 kernel and user segment selectors are fixed as kernel code `0x08`, kernel data `0x10`, user code `0x1b` and user data `0x23`. Interrupt/exception entries accept only the kernel code selector, and runtime IDT entry points must be upper-half kernel addresses.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin specifies upper-half x64 mappings and architectural exception delivery but not a GDT layout. A fixed minimal layout keeps the syscall, IRET and IST contracts exact; rejecting low-half IDT offsets prevents an exception entry from escaping the kernel half.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1309, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
