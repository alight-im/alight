import DocKit

/// DocKit conversion of `OB-122` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-122 — The remote stub answers the protocol's binary memory read x with the same read the…", path: "tarwin/decisions/ob/ob-122-the-remote-stub-answers-the-protocol-s-binary-03383a08")
enum DecisionOB122TheRemoteStubAnswersTheProtocol03383A08 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The remote stub answers the protocol's binary memory read `x` with the same read the hexadecimal `m` performs: one bounded snapshot of the exact range taken whole before the frame starts, then each memory byte carried once on the wire with the output escape (`}` plus the byte XOR 0x20) over `$`, `#`, `}` and `*`. No capability is advertised for it in `qSupported`: the protocol negotiates binary transfers by probe-and-fall-back, so a debugger that never asks keeps the exact hex path and one that asks reads at half the wire cost.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires the GDB remote protocol but does not enumerate its memory transfer forms. Before this decision the stub implemented only the hexadecimal read, so a debugger reading kernel memory over the polled serial line or the bounded TCP endpoint paid two wire bytes for every memory byte; at a serial line's rate that is the difference between minutes and half-minutes for the memory reads a boot-failure diagnosis is made of. Binary output is exact rather than an encoding preference because the escape is the protocol's own and the checksum covers the escaped bytes as emitted; escaping `*` beside the three required bytes is necessary because an unescaped `*` followed by a printable byte is run-length encoding on the wire, never a memory byte. The snapshot-before-framing rule of `m` applies unchanged: a translation-backed accessor that fails mid-range produces one error reply, never a torn partial packet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3123, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
