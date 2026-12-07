import DocKit

/// Conceptual contract of hosted system-call entry validation: how a hosted
/// trap frame reaches the production system-call dispatcher and why the
/// result is evidence about the architecture row rather than another
/// dispatcher model.
@DocPage(title: "Hosted system-call entry validation", path: "tarwin/arch-hosted/system-call-entry-validation")
enum HostedSystemCallEntryValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The hosted machine has its own system-call convention: the call number is in general register sixteen, logical argument words zero through seven are in registers zero through seven, the four result words return in registers zero through three, and the exception frame's program counter is already after the four-byte instruction. The validation port does not implement a second dispatcher for that row. `dispatchHostedSystemCall` is only the architecture trap-body translation: it reads the hosted frame, runs tarwin-syscall's production `dispatchCall`, and writes the result registers only for an ordinary return. Origin validation, assigned-number and signature refusals, argument-tail copying, observer pairing, exit control flow and result discipline therefore remain in the same code the hardware architectures use.
        """#)

        DocText("Why machine entry matters").docHeading(1).tocID("machine-entry")

        DocText(#"""
        Calling the portable dispatcher directly proves its arithmetic, but not the boundary section 10.2 gives user code. The hosted validation enters through `HostedMachine.executeSystemCall` instead. The machine places the number and arguments in their registers, advances the frame past the instruction, takes a real `.systemCall` exception on the calling CPU, masks interrupts, invokes the installed kernel handler, restores the interrupted mask and compares the resumed thread state. A passing test therefore proves two joins at once: the handler translates the frame correctly, and the production dispatcher leaves every non-result piece of state as the architecture contract requires.
        """#)

        DocText(#"""
        This distinction is sharpest for failures. A forbidden instruction origin is not a system call and produces no observer traffic. The hosted port writes no partial results for `.terminateBadOrigin`; process or thread exit likewise writes nothing when the dispatcher answers `.stopCaller`. The kernel composition owns what happens next — terminating the process or switching away from the consumed context — because those are scheduler and process operations, not properties of the architecture translation. What the port must guarantee is narrower and exact: user execution never sees a fabricated ordinary return for either outcome.
        """#)

        DocText("Arguments and user memory").docHeading(1).tocID("arguments-user-memory")

        DocText(#"""
        The hosted row has eight direct argument registers. For a signature wider than eight words, the portable dispatcher treats the final direct word as the address of an aligned user-memory tail block. The validation composition uses the production `UserCopyProvider` over `HostedUserCopy`, so those tail words arrive through the hosted machine's checked user-address-space accesses. A bad tail is a fault-recoverable copy failure and an invalid-call answer; it is never a host pointer dereference, kernel fault or partially observed argument block.
        """#)

        DocText(#"""
        The register round trip and tail-copy tests use real mapped user pages. Assertions are behavioral: the provider receives the exact logical word sequence, the frame's non-result registers and thread pointer are unchanged, observer entry precedes observer exit, and a call from outside the admitted LibTessera range neither invokes a provider nor reports a system-call hook event. The hosted conformance system-call case includes the same machine-entry row beside the hardware trap bodies, so the evidence runner exercises the register-preservation contract rather than only the machine's bookkeeping helper.
        """#)

        DocText("Per-CPU scratch").docHeading(1).tocID("per-cpu-scratch")

        DocText(#"""
        The dispatcher requires private mutable word storage for gathered arguments. `HostedSystemCallScratch` allocates a fixed slice for every hosted CPU when the composition is built. Lookup is arithmetic from the calling CPU number: no allocation, lock or scan of the CPU population occurs in the exception path. This mirrors the hardware composition rule that entry storage is fixed before interrupts and system calls are enabled. A slice is private to one active entry on its CPU; the portable dispatcher never retains it after the provider returns.
        """#)

        DocText(#"""
        Hosted evidence remains development evidence. It does not replace native aarch64, x64 or rv64 trap probes, because those architectures still own their real instruction encodings, register banks and privilege transitions. It does close a different gap deterministically: the hosted machine's architecture-neutral row is no longer only model bookkeeping. It is exercised end to end by the same production dispatcher a kernel package composes on hardware.
        """#)
    }
}
