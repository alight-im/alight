import DocKit

/// DocKit conversion of `AX-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-029 — x64 exception dispatch treats the synthetic syscall frame vector 256 as a system call…", path: "tarwin/decisions/ax/ax-029-x64-exception-dispatch-treats-the-synthetic-syscall-frame-b65ff0ed")
enum DecisionAX029X64ExceptionDispatchTreatsTheSyntheticB65FF0ED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 exception dispatch treats the synthetic syscall frame vector 256 as a system call only for a user-origin frame, treats hardware vectors 32...255 and NMI as interrupts independent of origin, and treats #MC as machine-check evidence independent of origin. A kernel-origin #PF is recoverable only when its RIP exactly matches a published user-copy access label; all other kernel synchronous vectors panic. A user #NM becomes the AMX first-use trap only when IA32_XFD_ERR is exactly the XTILEDATA component bit 18. AMX machine admission sets both XCR0 tile components 17 and 18 together, while IA32_XFD bit 18 is the per-thread lazy admission control; unrelated XFD and XCR0 bits are preserved.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.4 requires exact user/kernel fault separation but does not assign the x64 vector-level dispositions. The synthetic syscall vector is already outside the architectural IDT range, so origin validation prevents corrupt kernel state from masquerading as a call. X64's dynamic user XSAVE component is XTILEDATA, not XTILECFG; requiring the exact error bit avoids enabling a large unit on an ordinary #NM or ambiguous XFD evidence, while setting both XCR0 components together is the architectural requirement for coherent AMX state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1536, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
