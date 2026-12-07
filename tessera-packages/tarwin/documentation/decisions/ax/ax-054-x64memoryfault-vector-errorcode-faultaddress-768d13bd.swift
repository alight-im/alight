import DocKit

/// DocKit conversion of `AX-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-054 — x64MemoryFault(vector:errorCode:faultAddress:instructionPointer:fromUser:copyFaults:)…", path: "tarwin/decisions/ax/ax-054-x64memoryfault-vector-errorcode-faultaddress-768d13bd")
enum DecisionAX054X64memoryfaultVectorErrorcodeFaultaddress768D13BD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `x64MemoryFault(vector:errorCode:faultAddress:instructionPointer:fromUser:copyFaults:)` is the x64 half of the page-fault entry, as `armMemoryFault` is aarch64's (AA-053). It answers only #PF, and returns nil for an error code with the reserved-bit flag (a corrupt paging entry), the SGX flag, any bit it does not know (HLAT, the AMD reverse-map check) or a combination the architecture never reports (a protection key on a translation that is not present, a fetch that writes or is a shadow-stack access). `X64MemoryFault` carries CR2 as reported, the access (execute for a fetch, else write or read), the origin, the cause (`translation` when the present flag is clear, else `permission`), whether the access was a shadow-stack one, whether a protection key refused it, and for a user-copy access the routine's fixup. The three enumerations have the raw values of TarwinMM's `PageFaultAccess`, `PageFaultOrigin` and `PageFaultCause`; x64 has no tag-check cause. The origin follows the access and not the frame alone: `user` needs a user frame and the error code's user flag; a supervisor access the processor makes on its own while user code runs (a descriptor table, the task state segment, a supervisor shadow stack) is `kernel`; `kernelUserCopy` needs a kernel frame, a supervisor data access and an exact match of the instruction pointer in `X64ExpectedUserCopyFaults`, so the kernel's `WRUSS` is `kernel`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.5 and 18.4 have the trap handler decode the fault and hand it to the memory manager; the package had `X64PageFaultError` and `x64ExceptionDisposition`, which alone fails every copy from memory that is not yet resident and cannot tell the memory manager what was accessed. CR2 needs no rewriting: a page fault's address is always canonical and the port turns no linear-address masking on. A fault on a kernel structure taken while user code ran must reach the kernel-fault answer (a panic), not the user thread's exception channel, which the frame's privilege alone would choose. The fetch flag is reported because the kernel sets EFER.NXE and CR4.SMEP (AX-042).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2527, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
