import DocKit

/// Conceptual documentation for validation and normalization of the public
/// `LaunchOptions` input before a launch can consume handles or execution
/// resources.
@DocPage(title: "Process launch options", path: "tarwin/task/process-launch-options")
enum ProcessLaunchOptionsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `Process.launch` is asynchronous, but validation of its fixed input is not. The fixed 64-byte `LaunchOptions` record is the caller's only statement of the diagnostic name, LaunchInfo memory, parent-supplied startup-entry list, suspension and inheritance flags, confinement, target job and main-thread stack request. Once the kernel accepts the launch submission, the parent's startup handles are consumed just as they would be by a channel write. Every rule that can be decided before that consumption therefore has to run before it, and no failure may leave half of the option list moved into a launch record. `ProcessLaunchOptionsContract` is the task package's semantic normalization boundary for that input.
        """#)

        DocText("Fixed shape is exact").docHeading(1).tocID("fixed-shape-is-exact")

        DocText(#"""
        The wire record is exactly 64 bytes. The name byte count is limited to 64, a positive-length name may not use the null address, and the copied bytes must be whole well-formed UTF-8 in parity with the Launcher's strict zero-copy `LaunchRequest` view. Unknown flag bits and nonzero reserved space are malformed, and a nonzero startup-entry count must have a nonzero eight-byte-aligned base because every entry contains a 64-bit handle. The count is also bounded by the Startup message's 64-handle architecture before any copying work is proportional to caller input. A zero-length entry list may carry a null or otherwise irrelevant address because no bytes are read through it. User-memory range proof is deliberately not duplicated here: the syscall owner still proves that the name and entry bytes are readable user memory, while this contract decides what those copied bytes mean.
        """#)

        DocText("Zeros are selectors, not invented policy").docHeading(1).tocID("zeros-are-selectors-not-invented-policy")

        DocText(#"""
        A zero stack size means the system-information owner's default main-thread stack size. The contract refuses if that default is absent rather than silently inventing a machine-wide constant; an explicit nonzero stack size is preserved exactly. Zero-valued memory and job handles remain optional object references, not errors at this layer: zero memory means no LaunchInfo block and zero job means the caller's job. Type, rights and object lifetime are the object owner's proofs and are not approximated by inspecting the integer values.
        """#)

        DocText("Flags become immutable launch evidence").docHeading(1).tocID("flags-become-immutable-launch-evidence")

        DocText(#"""
        The three version-one flags have distinct owners after validation. `SUSPENDED` becomes immutable launch evidence from which process execution constructs its initial process-wide dispatch veto: the main thread is validly created but no user-dispatch restore proof is issued until a Manage-authorized resume. `INHERIT_QOS` selects the launching thread's already proven class for the main thread; without it launch selects the platform default class. A malformed caller class is refusal, never a clamp. `CONFINED` becomes immutable launch evidence carried in `ProcessLaunchContract`, because namespace, sandbox and startup composition must all agree whether the child sees only the platform runtime plus its bundle and container authority. Recording both bits once prevents lifecycle, namespace, sandbox and startup owners from making divergent decisions while constructing the same process.
        """#)

        DocText("Startup entries are validated before authority moves").docHeading(1).tocID("startup-entries-are-validated-before-authority-moves")

        DocText(#"""
        The normalized entry count and the copied entry list must describe the same array. `validateCopiedInitialEntries` first proves that exact count equality, then invokes the Startup contract's parent-authority validation: only standard streams or application tags 4096 and above, nonzero distinct handles, no duplicate tags and no rights mask wider than the source rights. This ordering matters because submission consumes parent handles. Validation of one list followed by transfer of another, or transfer before validation, would turn malformed input into irrecoverable partial authority.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Behavioral tests prove exact normalization of the fixed record, byte-counted UTF-8 diagnostic names including interior NUL, malformed UTF-8 refusal in parity with the Launcher's strict request view, explicit and defaulted stack selection, exact QoS inheritance, malformed-shape refusals, count binding and startup-authority refusal before handle consumption. Scale coverage repeatedly validates maximum-size entry lists. The tests do not themselves prove user-memory copying, object type or rights resolution, Launcher bundle containment, namespace enforcement of confinement or asynchronous completion delivery; those remain with the syscall, object, Launcher and namespace owners that compose this contract.
        """#)
    }
}
