import DocKit

/// Conceptual guide to composing the probe provider into a kernel.
@DocPage(title: "Tarwin probe kernel integration", path: "tarwin/probes/kernel-integration")
enum ProbeKernelIntegrationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Probe kernel integration is a lifetime composition, not merely a system-call registration. The signed image, its hook publication, its pinned map memory and its Probe object capability must have exactly one lifetime edge: the probe is visible only after attachment succeeds, it remains executable while any handle or in-flight hit owns it, it disappears from the hook immediately when the object is destroyed, and its text and map pins are released only after every running hit has drained.
        """#)

        DocText("Composition pieces").docHeading(1).tocID("composition-pieces")

        DocText(#"""
        `KernelProbeSpace` owns fixed slabs for Probe object headers, attachment records, image storage, dispatcher-loaded images, map bindings, locks and owner cells. Nothing is allocated during attach or detach. `KernelProbeContext` decodes the seven-word `Probe.attach` call, copies the image-plus-signature wire once, resolves the Probe resource and Memory-object map handles, and publishes the object handle only after all authority, manifest, verification, pinning and hook-publication steps succeed.
        """#)

        DocText(#"""
        `ProbeKernelMachine` is the production machine adapter. It forwards every ordinary `CallMachine` and `ProbeCallMachine` operation to the kernel's base machine, but routes object destruction first to `KernelProbeSpace.destroy`. That route only queues the object because destruction can happen beneath handle-table, process-teardown or object-layer locks. A composition must not hand-edit this rule into an unrelated machine implementation; using the adapter keeps the Probe lifetime edge total and testable.
        """#)

        DocText(#"""
        `ProbeLifecycleProvider` wraps the composed object or handle provider chain. The wrapped provider still owns call routing, authority and results. After each invocation returns, the wrapper performs one settle and reclaim round outside the handle-table locks. The fast path is two atomic checks when no probe is pending or retired, so ordinary system calls do not scan probe history. `ProbeKernelMaintenance` exposes the same round for the timer tick or an idle CPU.
        """#)

        DocText("Destruction protocol").docHeading(1).tocID("destruction-protocol")

        DocText(#"""
        The destruction hook never unseals text or unpins maps directly. It marks the Probe object dead and links it to fixed work storage. Settlement unpublishes the image from its hook first. If a hit registered before unpublishing is still inside, the object remains queued and the image stays sealed with every map pinned. When the hit count reaches zero, settlement unseals text, deinitializes each exact map owner, unpins its token and retires the slot. Reclaim returns retired slots only after the object-space read epoch proves readers are gone.
        """#)

        DocText(#"""
        This is the ordering required by the no-loadable-module rule: authority cannot outlive the capability, yet executable memory can never vanish under a running hit. A double close, wrong object kind, wrong koid or ordinary non-last close does not detach. A duplicated or transferred Probe handle extends lifetime exactly through the generic capability rules.
        """#)

        DocText("Required kernel wiring").docHeading(1).tocID("required-kernel-wiring")

        DocText(#"""
        A complete kernel composition constructs the hook directory and dispatcher at boot, registers the canonical kernel-wide observation sites through `ProbeCanonicalHookSet` before any kernel-specific point, creates and seals the Probe resource registration, lays out fixed probe-space, verifier and instruction-meter storage, then constructs one `VerifiedProbeKernelIntegration`. `ProbeKernelStorageLayout` is the probe-space part of that boot composition: one checked computation places records, object headers, dispatcher-loaded images, exactly 64 owner bindings and locks per probe, aligned owner cells, the page-aligned image slab and hook-point storage in one pinned extent, and its `install` operation initializes the caller-pinned hook directory and probe space only when the whole extent satisfies those facts and the two object locations are aligned and disjoint from every backing slab. `ProbeVerificationStorageLayout` is the matching verifier half: it sizes canonical-signing-input scratch and ML-DSA work lanes in one page-rounded extent and refuses a verifier object that overlaps its backing memory. `ProbeVerifiedBackingStorageLayout` completes the machine backing half: it sizes exactly two executable-protection ranges and 64 map pins per simultaneous Probe object, proves the backing-store object disjoint from those tables and installs the store over them without allocating or taking ownership from the boot allocator. `ProbeDispatcherStorageLayout` is the native-execution half: it sizes the dispatcher's helper-frame and running-image slots for exactly the policy CPUs in one page-rounded extent and installs the noncopyable dispatcher only when its object is aligned and disjoint from that per-CPU state. `ProbeInstructionMeterStorageLayout` is the run-time-bound half: it sizes one atomic bitset for exactly the same CPU population and installs `ProbeInstructionMeters` only when its object is outside those evidence words. The kernel boot allocator still owns memory; the package owns the arithmetic and invariants. `VerifiedProbeKernelIntegration` then validates both cross-package contracts before boot completes: each probe image slot must hold the verifier's maximum image plus the canonical detached signature, and the referenced execution dispatcher and meter bitset must each cover exactly the probe policy's CPU population. Because integration stores that noncopyable dispatcher itself, the architecture trap entry points and a `KernelProbeDispatcherPlatform` observation adapter all share the one object whose running-image slots define execution ownership; there is no wrapper object to unwrap or second closure to drift out of agreement. Its `machine`, `maintenance` and `lifecycleProvider` methods assemble `VerifiedProbeMachine`, `ProbeKernelMachine` and the lifecycle adapter in the required order rather than leaving that ordering to call-site convention. Every image slot remains page aligned because the first page of every resident image becomes the read-only helper-vector page directly below canonical text. The architecture port supplies the current-helper-frame symbol, maps the helper vector, performs instruction-fetch synchronization and resumes probe traps through the integration's `currentFrame` and `trapResume` boundary, while observers enter hooks through its one validated dispatcher rather than capturing a second execution object.
        """#)

        DocText(#"""
        `VerifiedProbeBootStorageLayout` is the composition-level memory contract above those individual layouts. It derives every resident image slot from the verifier's maximum image plus the exact detached-signature bytes, places probe-space, verifier, backing-store, dispatcher, instruction-meter and live-train-trust backing in one page-aligned extent, and validates all seven object locations against each other and every backing byte before initializing any of them. Installation constructs the hook directory, probe space, revocation directory, signature verifier, backing store, dispatcher and meter object as values first, registers the canonical scheduler, system-call entry, system-call exit, block, file and audit hooks in that order, then initializes their pinned locations only when every constructor accepts. The returned `canonicalHooks` are the only identifiers later boot code may use when signing or attaching to those kernel-wide sites. The trust factory receives the pinned revocation-directory address during construction so the verifier's trust source and the directory the kernel later updates are necessarily the same object. This removes the remaining hand-assembly gap in which individually correct layouts could still be concatenated with mismatched image capacity or CPU populations, overlapping objects or a second dispatcher.
        """#)

        DocText(#"""
        The call table is likewise one typed composition, not four objects assembled by convention. `ProbeKernelIntegration.callProvider` creates the Probe-aware machine first, passes that exact machine to the calling thread's `KernelCallContext` factory, constructs `ProbeAttachCalls` over `KernelProbeContext` and the same pinned probe space, routes attach beside the kernel's other providers with `CallProviderRouter`, then wraps the routed chain in `ProbeLifecycleProvider`. `VerifiedProbeKernelIntegration.callProvider` inserts the verified machine into that chain, so signature admission, W^X sealing, object destruction and post-call settlement all belong to one machine generation. The construction closure is not retained at run time, routing has no heap type erasure, and duplicate ownership of a call number remains fail-closed router evidence rather than a precedence choice.
        """#)

        DocText(#"""
        Probe attachment is fail-closed meter evidence: `ProbeCallMachine.probeInstructionMetersArmed(cpus:)` must prove that every CPU in the kernel policy has reserved its exact kernel-mode retired-instruction counter before any image byte is copied or authenticated. Otherwise `Probe.attach` answers unsupported, because a zero-reading meter would make the static bound vacuous. In the complete boot composition the query reads `ProbeInstructionMeters`, not an advisory whole-machine boolean: the architecture records a CPU only after its counter reservation is boot-persistent, `armInstructionMeters` retries exactly the CPUs missing after a partial boot failure, and the machine adapter refuses attachment until every policy CPU has that recorded evidence. Network and trace services receive the Probe resource according to system policy and attach packet, endpoint and observer probes through the same signed path. Until the complete composition rows are present in a booted kernel image, package and hosted evidence remains partial rather than section 27 completion.
        """#)
    }
}
