import DocKit

/// Conceptual contract of hosted nested-virtualization validation: how real
/// trap-and-redirect outer hardware, the architecture-neutral nested engine
/// and one guest memory system compose without test-only shadow state.
@DocPage(title: "Hosted nested virtualization validation", path: "tarwin/arch-hosted/nested-virtualization-validation")
enum HostedNestedVirtualizationValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 23.6's nested-virtualization contract crosses three ownership boundaries. The outer CPU and its trap-and-redirect behavior are hardware. The inner CPU is the architecture-neutral engine tarwin-hv owns. The memory, stage-two table, counter, cancellation latch and physical-interrupt facts beneath both are the machine's. Hosted validation is useful only if those owners meet directly: a test that copies the register page, shadows memory or reimplements reflection would prove the copy, not the port.
        """#)

        DocText("One outer entry, one instruction account").docHeading(1).tocID("outer-entry")

        DocText(#"""
        `HostedNestedOuterCPU` enters the real outer vCPU through `HostedVirtualizationUnit.enter`. A redirected nested-register access never leaves the hardware; `enterGuest` leaves the program counter at the instruction and reports `.nestedEntry` without counting it as complete. The nested engine reserves exactly one instruction for that entry before it starts an inner quantum. When reflection is required, `completeNestedEntry` skips exactly the pending instruction in the same outer CPU state. When the outer VMM intercepts the inner exit, no completion occurs, so the next outer entry resumes at `enterGuest` rather than behind it.
        """#)

        DocText(#"""
        The whole coordinator run must execute on the hosted machine CPU that owns the outer vCPU. This is architectural context, not a locking convenience: inner counter reads, predictor and buffer effects, cancellation and physical-interrupt observations belong to the same processor edge as the outer entry. Splitting the composition into one machine entry per outer instruction would make the inner engine observe a different machine context from the outer vCPU it is nested beneath.
        """#)

        DocText("Memory and translation are shared").docHeading(1).tocID("memory")

        DocText(#"""
        `HostedNestedStageTwo` performs a fresh uncached lookup in the outer guest's real `HostedGuestSpace` for every inner access. Missing and permission outcomes remain distinct, and a write lookup marks the hosted dirty log because the inner access is a real guest write. `HostedNestedMemory` interprets the resulting host addresses as the same backing bytes the outer stage-two entries name. Neither object keeps a shadow table or cached displacement across invalidations.
        """#)

        DocText(#"""
        The memory adapter's host-memory window is pinned caller state, as physical memory is on hardware. Word accesses are naturally aligned little-endian words, byte accesses are width-exact, and an out-of-window access fails before its first byte moves. Those rules matter because nested writeback is architectural evidence: a partially written register page would be a corruption no guest hypervisor is required to interpret.
        """#)

        DocText("Machine facts are not test scripts").docHeading(1).tocID("machine-facts")

        DocText(#"""
        `HostedNestedHardware` connects the engine to the machine's invariant counter, physical-interrupt pending edge, predictor and buffer model and the outer vCPU's cancellation latch. A direct-injection interrupt file can supply file interrupts through the same claim edge hardware uses. Nested confidential attestation remains absent because the hosted machine does not admit the nested/confidential combination; the adapter does not manufacture a report to make a test pass.
        """#)

        DocText(#"""
        `hostedNestedCoordinator` derives the nested control architecture, register-page granule, port-I/O support and counter-scaling support from the same hosted capability facts used by create admission. The outer-intercept mask remains caller policy. This keeps architecture selection out of test fixtures while leaving hypervisor policy where section 23.6 puts it.
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocText(#"""
        The behavioral validation runs a real outer instruction stream through hosted hardware. Its first instruction reads the inner program counter through the redirected register window, `enterGuest` transfers control to the production engine and an inner hypercall writes its evidence back through the shared stage-two memory. Ordinary reflection completes `enterGuest` and the following outer hypercall runs once; outer interception leaves it incomplete. Exact-budget runs prove that the redirected access, nested-entry reservation and inner quantum share one instruction account, including the case where no whole inner quantum remains.
        """#)

        DocText(#"""
        Focused validation covers the conversion boundary as well: a real missing-stage-two store keeps its address, write direction, width, register, value and missing/permission distinction; system-register and port-I/O evidence keeps direction and operand shape. The hosted conformance row `hv.nested-virtualization` is development evidence only. It does not execute VMX, SVM, ARMv8 nested virtualization or rv64 nested H on native hardware and never substitutes for the architecture acceptance runs of section 1.4.
        """#)
    }
}
