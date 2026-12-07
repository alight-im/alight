import DocKit

/// DocKit conversion of `AA-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-053 — armMemoryFault(slot:syndrome:faultAddress:exceptionLink:copyFaults:translationControl:)…", path: "tarwin/decisions/aa/aa-053-armmemoryfault-slot-syndrome-faultaddress-exceptionlink-72de7ae2")
enum DecisionAA053ArmmemoryfaultSlotSyndromeFaultaddressExceptionlink72DE7AE2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `armMemoryFault(slot:syndrome:faultAddress:exceptionLink:copyFaults:translationControl:)` is the aarch64 half of the page-fault entry. It answers only an instruction or data abort on an AArch64 synchronous vector whose status is a translation, access-flag, permission or synchronous tag-check fault, and returns nil for everything else (external aborts and parity errors, a syndrome whose FAR is not valid, address-size and alignment faults, TLB conflicts, unsupported atomic updates, unknown statuses, undefined syndrome bits). `ArmMemoryFault` carries the address, the access (execute for an instruction abort; write only when WnR is set and CM is clear), the origin (user, kernel user copy, kernel), the cause, whether the access was a guarded-control-stack one, and for a user-copy access the routine's fixup. The three enumerations have the raw values of TarwinMM's `PageFaultAccess`, `PageFaultOrigin` and `PageFaultCause`. The top byte of the address is replaced by the sign extension of bit 55 only where the TCR_EL2 value given says translation ignored it for that access (TBI0/TBI1, not for a fetch under TBID0/TBID1), and always for a tag-check fault.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.5 and 18.4 have the trap handler decode its syndrome and hand the fault to the memory manager, and the package had the syndrome fields but no decision of which aborts are page faults. The package sits below TarwinMM, so it cannot return `PageFault` itself; equal raw values make the conversion a cast the tests pin. An address whose top byte was not ignored is left as reported: turning it into its canonical alias would let the fault "resolve" on a mapped page and be taken again forever. A cache-maintenance fault sets WnR without storing, so treating it as a write would break copy-on-write sharing for an instruction that reads. A user-copy fault is first a page fault (the page may only need to be brought in) and the fixup is its failure path; `armExceptionDisposition` alone would fail every copy from memory that is not yet resident.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2378, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
