import DocKit

/// DocKit conversion of `EX-204` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-204 — Register-preservation conformance treats x64 rcx and r11 as architectural syscall…", path: "tarwin/decisions/ex/ex-204-register-preservation-conformance-treats-x64-rcx-and-r11-2fe88818")
enum DecisionEX204RegisterPreservationConformanceTreatsX64Rcx2FE88818 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Register-preservation conformance treats x64 `rcx` and `r11` as architectural syscall control state, not as general registers the kernel result path must preserve; every other non-result register is compared exactly. On aarch64 x0...x3 and on rv64 a0...a3 are the only writable result positions, so even the call-number register is preservation evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §10.2 requires preservation of registers not used for results while also noting the architectural x64 clobbers. A user program cannot observe a separate preserved `rcx` or `r11` across `syscall` independently of return control flow and flags, while every other mutation is observable and therefore exact conformance evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3017, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
