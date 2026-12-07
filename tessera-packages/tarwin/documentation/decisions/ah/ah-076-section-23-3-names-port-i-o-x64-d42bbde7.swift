import DocKit

/// DocKit conversion of `AH-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-076 — Section 23.3 names port I/O (x64) among the virtual-CPU exits but does not state how…", path: "tarwin/decisions/ah/ah-076-section-23-3-names-port-i-o-x64-d42bbde7")
enum DecisionAH076Section233NamesPortID42BBDE7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 23.3 names port I/O (x64) among the virtual-CPU exits but does not state how the architecture-neutral interface carries it or when the hardware has it. In the hosted unit port I/O is optional x64 hardware: `HostedVirtualizationUnit(machine:portIO:)` with `portIO: true` has it, and a unit made without it treats the port instructions as undefined (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Virtualization.swift`). The model has two instructions, `readPort` and `writePort`, encoding a 16-bit port, a width of one, two or four bytes and one general register. Either stops the run as `.portIO` with the direction, port, width, register and the low bytes being written (zero on a read); the virtual machine monitor resumes the instruction with `skipInstruction` after it has done the access and, for a read, written the register. A confidential guest discloses the output register on a write and accepts the input register on a read, one register each way.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        x64 port I/O is neither memory nor a system register, so MMIO and system-register exits cannot express it; the exit must carry direction, width and data because decoding the intercepted instruction again would make the virtual machine monitor depend on guest memory that can change. Widths one, two and four are the widths of x64 `in` and `out`; an eight-byte access is two instructions there. Supplying a read result after the exit rather than in the exit record is the same completion shape as the rest of the model, and one disclosed or accepted register is the smallest confidential-computing boundary that preserves the instruction semantics. Making the feature optional keeps non-x64 machines honest. `VirtualizationTests` covers direction, width, data, completion and the absent feature; `ConfidentialGuestTests` covers disclosure and acceptance; `HostedMachineBenchmarks.testGuestPortIOExitDoesNotGrowWithMachineSize` measures the exit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2084, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
