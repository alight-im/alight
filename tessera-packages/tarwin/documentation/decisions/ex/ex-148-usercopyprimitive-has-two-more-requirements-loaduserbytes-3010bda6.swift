import DocKit

/// DocKit conversion of `EX-148` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-148 — UserCopyPrimitive has two more requirements, loadUserBytes(from:into:) and…", path: "tarwin/decisions/ex/ex-148-usercopyprimitive-has-two-more-requirements-loaduserbytes-3010bda6")
enum DecisionEX148UsercopyprimitiveHasTwoMoreRequirementsLoaduserbytes3010BDA6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UserCopyPrimitive` has two more requirements, `loadUserBytes(from:into:)` and `storeUserBytes(_:to:)`, each a whole byte copy; their defaults are the earlier loop (aligned words in the interior, bytes at the edges), so existing conformers are unchanged. `copyBytesFromUser` and `copyBytesToUser` check the range, then make one such call, and a failed load still zeroes the whole kernel buffer. The new package `tarwin-syscall/arch-copy` (`TarwinUserCopy`) holds `ArchUserCopy`, the conformer over the architecture package of the target being compiled (`armCopyFromUser`, `x64CopyFromUser`, `rvCopyFromUser` and their stores and single-word forms), and `ArchUserCopyFaults`, which answers the continuation address for a fault taken at one of those routines' expected instructions. Both exist only in a bare-metal Embedded build, where the routines exist. `TarwinSyscall` still depends on no architecture.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.3 requires copy routines with unprivileged loads and stores; the architecture packages had them and no system call used them. One call per copy lets the architecture's routine open and close user access once (`stac`/`clac`, `sstatus.SUM`) and move the bytes in its own loop, instead of once per word. The join is a package of its own so that a host build of the call layer links no architecture's assembly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 938, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
