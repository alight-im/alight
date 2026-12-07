import DocKit

/// Conceptual guide to the Tarwin native system-call boundary, exact dispatch,
/// user-memory copies, observers and first-entry construction.
@DocPage(title: "Tarwin system-call dispatch", path: "tarwin/syscall/dispatch")
enum SyscallDispatchGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The system-call layer is the narrow boundary at which user execution becomes kernel authority. Its job is not merely to indirect a call number to a function: it proves that the trap instruction came from the calling process's immutable LibTessera code range, gathers the train ABI's logical argument words without trusting user memory, routes the number to exactly one provider, preserves every architectural register the ABI reserves, reports entry and exit to the composed observer and returns or consumes the calling context according to the call's terminal semantics.
        """#)

        DocText("Boundary invariants").docHeading(1).tocID("boundary-invariants")

        DocText(#"""
        Every process carries the executable byte range of its LibTessera image. The loader records that range once in the process state; no later write can move it. Architecture trap entry reads the range from the trapping thread's process on every system call. An instruction outside the range is not a system call and is never reported as one: it is TARWIN-S0001 and ends the process. A nil range is empty evidence, not an absent check, so a process without recorded LibTessera code has no valid system-call instruction.
        """#)

        DocText(#"""
        A train-unassigned number and an assigned number with no provider are different failures. The first is malformed user input, because the number is outside the train ABI. The second is a hole in kernel composition. The exact dispatcher therefore answers InvalidArgument for the first and Unsupported for the second before copying any argument tail or invoking a provider. This distinction keeps a missing provider from masquerading as user error and keeps a forged number from reaching composition machinery.
        """#)

        DocText(#"""
        Appendix A.3 tail words are logical arguments, not a second ABI. When a call is wider than the architecture's direct argument registers, the last direct word is the user address of the tail block. The dispatcher validates the span, copies it with the owning provider's fault-recoverable user-copy hook into private kernel scratch and only then invokes the provider. A fault or malformed span is InvalidArgument. Insufficient dispatcher scratch is Internal because the caller cannot influence the kernel's scratch size. The syscall, provider, channel-call, launch and first-entry kernel modules compile with strict memory safety: raw-memory operations are explicit `unsafe` proof points inside validated primitives rather than ambient authority across provider logic.
        """#)

        DocText("Provider composition").docHeading(1).tocID("provider-composition")

        DocText(#"""
        Providers are value types composed in a static binary router. `argumentCount(for:)` is both ownership discovery and the trusted arity declaration: a number claimed by no provider is unsupported, while a number claimed by two providers is hidden as a composition error rather than being routed ambiguously. `invoke(number:words:)` receives exactly the logical words the arity promised. A provider still performs every handle type, rights, entitlement and object-state check itself; dispatch proves origin and wire shape, never authority.
        """#)

        DocText(#"""
        Providers that need no user-memory tail normally fail their copy hook closed. Providers owning wide calls implement the number-aware copy through the kernel's unprivileged byte copy. This number-aware routing is deliberate: an early register-only provider in the composition must not truncate or mis-copy the tail of a later provider. The copy hook receives kernel scratch only and must never construct a Swift pointer directly from a user integer address.
        """#)

        DocText(#"""
        Hiding a duplicated call is the run-time fail-closed behavior, not sufficient composition evidence. `ownership(of:)` preserves the reason recursively through nested routers: absent, unique or duplicated. `CallProviderCompositionInventory` validates a kernel's static expectation list against that evidence before the system accepts calls. It emits one row per expectation in order, separates a missing provider from a duplicated provider, rejects train-unassigned and repeated expectation rows, and fails closed when the caller's fixed uniqueness bitmap cannot cover the largest expected number. The summary is exact only when every row is a distinct train-assigned call with exactly one owner. `TarwinCallInventory` is the generated kernel-only indexed form of the train catalogue: its switch enumeration covers the sparse private banks without materializing a mutable array or requiring a heap before the kernel heap exists. `inspectGenerated` is the canonical boot entry for a kernel exposing that complete catalogue, while the enumerated and buffer forms remain available for a deliberate narrower fixed expectation list. Inspection uses fixed caller storage and is linear in the expectation list plus the static composition depth needed to answer ownership; it neither allocates nor scans queued runtime state.
        """#)

        DocText("User memory").docHeading(1).tocID("user-memory")

        DocText(#"""
        `UserCopyPrimitive` is the architecture boundary for every direct user-memory access. Implementations use the architecture's unprivileged load and store mechanism: ldtr/sttr on aarch64, SMAP bracketing on x64 and SUM-controlled accesses on rv64. Whole-byte-range hooks let one copy open and close user access once rather than once per word. The fallback byte and word forms exist only so a primitive can remain correct while an architecture completes its wide routines.
        """#)

        DocText(#"""
        `TarwinUserCopy` joins that protocol to the real architecture packages in freestanding Embedded builds. It also owns the expected-fault continuations: a fault at one of the copy routine's access instructions resumes at the architecture's failure return; any other kernel fault remains fatal. The core system-call module deliberately depends on no architecture package, so host builds do not link target assembly and bare-metal compositions select exactly one join.
        """#)

        DocText("Observation and terminal calls").docHeading(1).tocID("observation")

        DocText(#"""
        `CallObserver` is the system-call entry/exit hook required by the trace and probe sections. It is a static injection point, not a dependency on tarwin-trace or tarwin-probe. Entry carries the number and gathered logical words; exit carries the same words and the result. Calls refused after the origin proof are reported, including unsupported numbers and tail-copy failures. Bad-origin traps are not system calls and are not reported here. A dispatch with the empty observer compiles the hook away.
        """#)

        DocText(#"""
        Bad-origin termination instead reaches the canonical kernel log as TARWIN-S0001. `TarwinDiagnosticsKernel` supplies the composition adapters for both the exact decoders and the current production decoders: dispatch remains unchanged, observer behavior is untouched and only the `terminateBadOrigin` outcome writes one synchronous bounded report. The report carries the process koid, CPU-local timestamp supplied by trap composition and the reconstructed instruction address tested by the origin proof (or the malformed raw saved PC when reconstruction is impossible). A full or unattended ring never alters mandatory termination; diagnostics are evidence, not authority.
        """#)

        DocText(#"""
        Successful `Process.exit` and `Thread.exit` are terminal dispatch. The dispatcher returns `stopCaller` rather than treating success as an ordinary register result, because the calling context must never resume. Refused exits are ordinary results and do return. The coverage-guided fuzzer seeds both terminal paths and refusal paths so a provider cannot accidentally make termination observable as a user result.
        """#)

        DocText(#"""
        Result write-back is exact rather than maximal preservation. On x64 the architectural `syscall` instruction uses `rcx` for the return program counter and `r11` for flags, so those two frame fields are trap-control values, not ordinary user registers whose before-and-after equality proves correctness. LibTessera's stubs carry that control meaning around the instruction; the kernel still preserves the general register contract and writes only the ABI's result registers. The coverage oracle therefore excludes `rcx` and `r11` from x64 user-register preservation evidence while continuing to check the preserved integer set and private dispatcher scratch.
        """#)

        DocText("First entry").docHeading(1).tocID("first-entry")

        DocText(#"""
        First-entry construction is a separate composition edge because it joins two proofs that must happen in one order. The channel pair first revalidates the `ChildBootstrap` token against the exact child process, job tree, channel pair and initial translation root. Only then does the architecture constructor validate the entry, executable range, stack, guard, thread-control block and architecture control-flow state. `TarwinArmBootstrap`, `TarwinX64Bootstrap` and `TarwinRvBootstrap` implement that ordering for their targets. They decide no signing, key, PCR or launch authority; those belong to the loader, security and task compositions. The binders also carry shadow-control-stack evidence across the ordering boundary: rv64 uses the architecture proof's own exact extent and sizing fields, while `ArmChildControlStack` and `X64ChildControlStack` retain those fields beside the architecture proof. Evidence for a different root, virtual extent or ordinary-stack size is refused rather than being attached to the entered thread. aarch64's proof is optional only because FEAT_GCS is optional; x64's is mandatory because user CET is mandatory.
        """#)

        DocText(#"""
        The constructors are intentionally thin, but the x64 result is more than the raw architecture state. `X64InitialChildFrame` keeps the validated integer/XSAVE state with its control-stack proof, and its frame serializer writes both the ordinary IRET frame and the mandatory IA32_U_CET and IA32_PL3_SSP first-return words. Duplicating token validation or CET binding inside each kernel composition would invert the security boundary and make architecture differences obscure the invariant every target shares: the first frame may be published only when the bootstrap channel, machine-state proof and control-stack proof describe the same child, translation root and ordinary stack. The kernel-profile gate compiles each module only for its own architecture.
        """#)

        DocText("Evidence and remaining composition").docHeading(1).tocID("evidence")

        DocText(#"""
        Continuous fuzzing is a coverage feedback loop across process restarts, not a fresh random search each time a supervisor relaunches it. Coverage is deliberately path-sensitive: broad dimensions such as an argument-block arity or an accepted origin remain visible, but corpus feedback also uses pairwise dispatcher-decision edges and a full structural path edge. This prevents the seed corpus from saturating coverage merely by touching every independent dimension once, while raw argument and memory values never become coverage identities. The call-number mutation population selects exact rows of `TarwinCallInventory` as well as hand-picked boundary cases, so sparse private-bank calls enter both implemented and unimplemented dispatcher paths rather than fuzzing only the low public table. The syscall fuzzer snapshot carries the health prefix first and then the exact bounded inputs that earned coverage or counterexample evidence. Restarting continuous mode at the same health path restores that corpus automatically, while `--restore` can seed a one-shot or fresh campaign from explicit evidence. The restore parser accepts only the v1 envelope for the same syscall campaign identity, collection, architecture, method, surface, input population and complete mutation inventory, with dense ordered input sections; malformed or foreign evidence fails closed; a missing explicit restore file is an operator error rather than a silently fresh campaign. Only input bytes cross the boundary. The engine re-executes every restored input through the dispatcher oracle, so edge membership, failures and counterexample classification are reconstructed rather than trusting claims written in a host file. Replay itself is honest work: it costs one recorded dispatcher execution per restored input, while steady-state corpus storage remains bounded.
        """#)

        DocText(#"""
        Host unit tests prove argument gathering, exact refusals, observer ordering, register preservation rules and provider behavior. `tests/UserTrapProbe` executes real system-call instructions and bad-origin termination on the three reference ISAs. `tests/check-kernel-profile.sh` holds the kernel modules to the section 8.1 profile as freestanding Embedded Swift. These are strong boundary evidence, but they do not by themselves prove a complete booted userland: composition of every provider, memory manager, scheduler, launcher and service remains the integration evidence recorded in the coverage ledger.
        """#)
    }
}
