import DocKit

/// DocKit conversion of `PW-124` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-124 — The x64 idle ports enter HLT and processor-control port-read states through…", path: "tarwin/decisions/pw/pw-124-the-x64-idle-ports-enter-hlt-and-processor-0844298d")
enum DecisionPW124TheX64IdlePortsEnterHlt0844298D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 idle ports enter HLT and processor-control port-read states through `tarwin-arch-x64`'s `x64HaltWait` and `x64PortWait`; `TarwinPowerPortsX64Asm` and its duplicate routines are removed. The wake protocol of PW-095 and the other board admission decisions of PW-096 are unchanged, while a firmware port-read entry is neither advertised nor entered unless it forms the architecture package's validated `X64PortIdleState` exactly (a nonzero state port and a non-overlapping in-range four-byte settle read).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.1 does not care which assembly performs the wait, but x64 exception entry recognizes the architecture package's wait instructions so a trap landing on one resumes correctly. Keeping a second copy in the power port left a CPU able to return into a halt whose interrupt had already been taken, and made two owners maintain one hardware contract. The architecture implementation did not exist when PW-095 was written; now that it does, the port's responsibility remains admission, wake loss prevention and residency accounting, not duplicating the instruction sequence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2916, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
