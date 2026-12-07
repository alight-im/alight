import DocKit

/// DocKit conversion of `LT-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-026 — virtualCpuRun returns a VirtualCpuExit decoded from the kernel's twelve-word record on the caller's stack.", path: "tarwin/decisions/lt/lt-026-virtualcpurun-returns-a-virtualcpuexit-decoded-from-the-9d52b1d4")
enum DecisionLT026VirtualcpurunReturnsAVirtualcpuexitDecodedFrom9D52B1D4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `virtualCpuRun` returns a `VirtualCpuExit` decoded from the kernel's twelve-word record on the caller's stack. Decoding is strict: a reason outside the ten of section 23.3, a direction flag other than read or write, port facts on an exit that is not port I/O or that disagree with the exit's own address, width, direction or data, a port width other than 1, 2 or 4, a scalar port access with a count or a memory operand, hypercall facts on an exit that is not a hypercall, an immediate on a hypercall that is not HVC, or any reserved bit makes the call fail with `Internal` (subsystem Kernel) instead of returning a partly understood exit. These are the conditions `TarwinHV.encodeExit` refuses to encode; like it, the decoder accepts a port or hypercall exit that carries no further facts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A monitor emulates devices from this record; an exit it half-understands becomes a wrong device answer in the guest. The kernel never produces such a record, so the check costs a few compares on a path that already left the guest, and a mismatch between library and kernel of different trains shows as an error, not as guest corruption.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2198, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
