import DocKit

/// DocKit conversion of `OB-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-072 — The stub is run on a target by the conformance guest's trace.stop-all case…", path: "tarwin/decisions/ob/ob-072-the-stub-is-run-on-a-target-by-d758a579")
enum DecisionOB072TheStubIsRunOnAD758A579 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The stub is run on a target by the conformance guest's `trace.stop-all` case (`conformance/check-stop-guest.sh`) on the aarch64, x64 and rv64 QEMU machines, with LLDB on the host as the debugger. The guest composes `DebugTransport`, `DebugStopBoard`, `PolledSerial16550` (a PCI serial function's I/O ports) and `DebugTargetArchitecture`; the stop signal is a software-generated interrupt taken at EL2 on aarch64, the supervisor software interrupt through SBI on rv64 and a non-maskable interrupt through the local APIC on x64, and each entry stub saves the interrupted registers as a frame in the description's order and takes them back on resume, except the stack pointer, which is shown and not applied. The connection is the first byte received; the stub's own processor is thread 1 and writes to its registers are refused; continue and step are refused because nothing composed there would stop the machine again. The case observes that no processor ran between the stop and the detach and that each ran again after it, and the host test `guestProcessorsStoppedForLldbAreTheOnesLldbSaw` holds LLDB's output to the guest's capture: thread count, every program counter, the counting loop by LLDB's symbols, memory read and written, the register written. LLDB needs the image's load address said to it (`target modules load --slide 0`): the stub answers no `qOffsets`, the image runs where it was linked.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 names LLDB as the debugger; a stub tested only against a model of the protocol had never met it. LLDB 21 accepts the stub with the target description alone (no `qHostInfo`, `qRegisterInfo` or `vCont`), reading registers with `p`. A stack pointer written by a debugger would have the entry stub return on another stack with the frame left behind; a debugger moves a stopped kernel's stack only with a scheduler's cooperation, which the guest has none of.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 462, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
