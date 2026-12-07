import DocKit

/// Conceptual documentation for the process launch contract: immutable
/// identity, fail-closed pointer-authentication keys, machine state and the
/// startup-authority validation that runs before the main thread can run.
@DocPage(title: "Process launch contract", path: "tarwin/task/process-launch-contract")
enum ProcessLaunchContractGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin has no `fork` and no process that begins as a copy of trusted execution. Every process is created by the Launcher through one validated `ProcessLaunchContract`, and everything section 11.2 requires the kernel to record — identity, entitlements, pointer-authentication keys, memory-tagging mode, `vscale`, shadow-stack configuration, system-call range and the bootstrap channel — is immutable state of that contract. Immutability is the security property: because none of these values can change after creation, a machine-context restore that meets two different copies of any of them is looking at corruption, not at a process that reconfigured itself, and fails closed.
        """#)

        DocText("Identity is recorded, not derived").docHeading(1).tocID("identity-is-recorded-not-derived")

        DocText(#"""
        `ProcessIdentity` carries the application identifier, process identifier, developer team, code-signing source, developer mode and the main-process designation as launch-selected facts. The `isMain` bit is part of that immutable identity rather than a parallel constructor input, because two inputs that can diverge would let one object be the main process to one consumer and not to another. The same rule applies to LaunchOptions control facts: `ProcessLaunchContract.confined` records whether the child was confined, and `startSuspended` records whether its initial process-wide dispatch veto survives startup. Process execution constructs the initial suspension level from that contract bit, so lifecycle, namespace, sandbox and startup authorities cannot act on divergent copies of the same launch decision. The Launcher's entitlement derivation — the parent's set intersected with the executable's declared set — is enforced at construction: a contract whose entitlements exceed the inherited ceiling simply does not exist, so no later admission hook has to repair a process that escaped with too much authority.
        """#)

        DocText("Keys are kernel-generated and fail closed").docHeading(1).tocID("keys-are-kernel-generated-and-fail-closed")

        DocText(#"""
        Each process's five pointer-authentication keys — IA, IB, DA, DB and GA on aarch64 — are drawn inside the kernel at creation, ten 64-bit words of randomness once per process. They are never inherited, never supplied by userspace and shared by all of the process's threads. Generation is fail-closed in three ways: a randomness failure refuses creation, an all-zero key refuses creation, and a duplicated key refuses creation. The distinctness check is entropy hygiene rather than a claim that random collisions are architecturally forbidden; its real purpose is to reject broken constant entropy before it becomes predictable control-flow authority for every thread of the process. The validation runs on every ISA even though only aarch64 consumes the keys architecturally, so a future control-flow use on another target cannot inherit a weaker creation path.
        """#)

        DocText("Machine state is capability evidence").docHeading(1).tocID("machine-state-is-capability-evidence")

        DocText(#"""
        Memory tagging is machine evidence plus exact launch classification, never a per-process preference. Only aarch64 has the architectural mechanism, and only machine evidence that MTE is present on every processor may enable it. On such a machine section 13.11 admits exactly one mode: applications run asymmetric heap checking, while system processes, drivers and development builds run synchronous checking. Without MTE every subject's mode is disabled; a nominal tagging mode the machine cannot enforce is malformed launch evidence. `ProcessMemoryTaggingSubject` is the Launcher or kernel's classification input, and the constructor cross-checks development classification against immutable identity (developer signing in developer mode), so a developer-signed development build cannot quietly receive application-strength checking or an ordinary process be mislabeled as development. The shadow-stack configuration is likewise machine capability evidence rather than a preference: x64 CET and rv64 Zicfiss are baseline mechanisms that must be active for launch, while aarch64 GCS is active exactly when machine evidence proved FEAT_GCS. `vscale` records the vector length the process was admitted with, and the system-call range is the inclusive-start exclusive-end span of LibTessera's executable code. The range is architectural: the whole system-call instruction, not merely its first byte, must lie inside LibTessera code, matching the trap entry's rule, and user addresses are full 64-bit values so a high mapping cannot share a control range with unrelated low memory through truncation. Required ISA feature bits of the signed images are part of the same immutable admission: the scheduler may place the process only on CPUs satisfying every bit, and no restore composition may treat them as a mutable preference.
        """#)

        DocText("Startup authority travels in the channel").docHeading(1).tocID("startup-authority-travels-in-the-channel")

        DocText(#"""
        The bootstrap channel is the process's sole initial handle, and the handles the Launcher lists travel in that channel's Startup message rather than being preinstalled. `ProcessLaunchValidation` makes the channel rule exact before the main thread can become runnable: the channel named in the first-entry frame must be the contract's bootstrap channel, because startup authority is conferred only by the Startup message on that exact channel. `StartupMessageContract` then validates the message itself in parity with LibTessera's user-side parser — exact version-one byte count, one entry per received handle, every handle index in range and used once, zero reserved bits — and binds it to immutable launch identity, job membership, flags, nonduplicated valid tags and the contract's exact handle count. A missing channel is never valid. A missing message is not a failed ordinary launch: LibTessera defines that shape as an early system process. Admission therefore accepts it only when the immutable contract already has every entitlement, system memory-tagging classification, zero startup handles and no phantom handle count. A process with a Startup message must record the number actually conferred, and the architecturally visible argument of the first frame is the channel and nothing else, because spare registers or memory of unknown provenance are not authority. Channel messages cannot carry more than 64 handles, so a larger claimed count is malformed rather than truncated.
        """#)

        DocText("Validation precedes the first frame").docHeading(1).tocID("validation-precedes-the-first-frame")

        DocText(#"""
        The per-ISA frame constructors are gated composition, not convenience builders. Each one first proves the complete main-thread validation: the entry is the executable base plus the declared offset, the entry bytes carry the ISA's control-flow landing encoding, the main thread is still in its suspended creation phase for the same ISA, its argument is exactly the bootstrap channel, and borrowed evidence of the exact serialized Startup message validates as wire, identity, job, tag, flag, channel and handle-count authority. There is no boolean/count bypass in the frame edge; nil evidence is valid only for the early-system no-message shape. Only then does the constructor emit the frame, and the frame's control-flow activation must equal the immutable launch configuration — an aarch64 frame with inactive guarded control stack on a GCS machine is refused, as is any inactive shadow stack on x64 or rv64. The initial main-thread QoS selected by launch admission is recorded in the contract itself, so the lifecycle cannot construct a process whose first execution member diverges from what launch decided.
        """#)

        DocText("Construction is the only admission hook").docHeading(1).tocID("construction-is-the-only-admission-hook")

        DocText(#"""
        Initial process and main-thread construction proves the exact live job in the same prepublication edge as the immutable launch and machine state. A `ProcessExecutionLifecycle` cannot be constructed for a missing or terminal job, under launch denial, with entitlements outside the inherited ceiling or with the main thread's initial class above the inherited QoS ceiling. There is deliberately no separate later admission hook that could repair a leaked main thread: constructor failure is the correct composition because nothing has yet escaped to object, scheduler or freeze owners. Launch rollback of a never-started generation is the exact inverse of that same edge rather than a kill.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests prove fail-closed key generation under broken entropy, exact memory-tagging mode selection for every section 13.11 subject, refusal of tagging modes without machine evidence, development-classification consistency, mandatory and optional shadow-stack admission, startup-authority counting including exact early-system absent-message evidence, frame-constructor refusal on control-flow mismatch, job-ceiling construction refusal, exact LaunchOptions normalization and the immutable propagation of confinement and initial-suspension evidence. They do not themselves prove the Launcher's bundle containment check, how the Launcher first classifies a bundle as system, driver or application, the namespace projection that enforces confinement, the loader composition that supplies the executable bytes, or the architecture programming of keys, tag-control and control-flow registers; those owners consume this contract as their exact input.
        """#)
    }
}
