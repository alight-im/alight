import DocKit

/// DocKit conversion of `EX-200` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-200 — The per-process system-call range is write-once state recorded through…", path: "tarwin/decisions/ex/ex-200-the-per-process-system-call-range-is-write-bc367c14")
enum DecisionEX200ThePerProcessSystemCallRangeBC367C14 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The per-process system-call range is write-once state recorded through `ProcessCallState.recordSystemCallRange`, which refuses a second recording. `Process.create` records it from the image when the image carries one; a composition records it itself, before the process's first trap, for a process it makes without the Launcher call — the first process of the boot, which never passes through `Process.create` but does carry LibTessera. A process that never has one recorded keeps nil, which the trap entry treats as an empty range.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §10.1 makes no exception for the boot process: every system-call instruction of every process is inside LibTessera's recorded range or the process ends. The image-field path of EX-199 covers Launcher-made processes only, and a plain writable field would let a later write move the boundary under a running process, which no part of the system may do — a process's LibTessera mapping is fixed for its lifetime, so write-once is the exact contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3013, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
