import DocKit

/// Conceptual contract of hosted hypervisor validation: how the machine's
/// virtualization hardware model, `TarwinArchHostedHV` and tarwin-hv's
/// production rules compose without a second implementation.
@DocPage(title: "Hosted virtualization validation", path: "tarwin/arch-hosted/virtualization-validation")
enum HostedVirtualizationValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 23's hypervisor contract has two halves that must meet without either being rewritten for a test. The hardware half owns stage-two translation, translation-cache invalidation, guest instruction execution, architectural exits and cancellation. The kernel half owns create admission, object authority, mapping lifetime, virtual-CPU creator ownership, request-exit state and the fixed exit record a VMM consumes. The hosted machine already models the first half with real guest instructions in memory. `TarwinArchHostedHV` is the port that connects it to tarwin-hv's production second half.
        """#)

        DocText("Admission and object shape").docHeading(1).tocID("admission")

        DocText(#"""
        Create capabilities are derived from the hosted virtualization unit rather than asserted by a test: stage two, list-register interrupt control and the architectural counter exist, guest-address width is the unit's width, direct injection remains an optional acceleration rather than the controller capability itself, and optional architecture feature groups are absent because the hosted instruction model implements none of those architectural closures. A nested machine is admitted when the unit has trap-and-redirect hardware. Nested confidential machines are absent because the machine deliberately refuses nested state for a confidential guest; that combination requires separate isolation evidence production admission does not invent. Production `admitGuest` then decides authority, population, malformed-feature and unsupported-feature outcomes. The port does not translate an unauthorized or unsupported create into an object-shaped success.
        """#)

        DocText(#"""
        A `HostedVirtualMachine` exists only after that production admission accepts it. Its stage-two space is the machine's translation input and its virtual CPUs are real `HostedGuestCPU` objects. The extra object state carried by the port is only the state tarwin-hv itself defines: a `GuestExtent` lifecycle for each backing interval and a `VirtualCpuState` creator/run latch for each virtual CPU.
        """#)

        DocText("Mapping lifetime is real").docHeading(1).tocID("mapping")

        DocText(#"""
        Mapping is not a table mutation wrapped in conformance language. Production `changeMapping` dispatches the map and exact-length unmap operations into `GuestExtent`: mapping validates guest and backing ranges, pins the backing token and only then calls the port's install edge, which creates the hosted stage-two entries. Retirement follows the production order in the opposite direction: detach the guest range, complete the machine's broadcast invalidation, and only then drop the pin. A partial or mismatched unmap length is refused before detachment. A unit without broadcast invalidation cannot claim this composition completed by itself, because interrupt delivery is not invalidation completion.
        """#)

        DocText(#"""
        Write trapping uses the same production lifecycle rather than a separate boolean. Removing write access is the table detach edge, the machine keeps stale cached translations until invalidation, and the reinstall restores exactly the permission production requested. The conformance guest executes a real store through the mapping first, then repeats it while trapped. The trapped instruction produces a production MMIO exit with address, direction, width, register and data, and no part of the write reaches memory. Releasing the trap and skipping the completed instruction does not replay it.
        """#)

        DocText(#"""
        Dirty collection has the same cache discipline. The hosted CPU is allowed to keep a writable translation whose dirty bit was already set, so clearing the table bit without invalidation would let a later write reuse that cache entry and never dirty the table again. The port therefore invalidates the range before taking marks back. Conformance proves the behavioral consequence: a guest writes once, the bit is collected and cleared, the same guest writes again, and the second write is still present in the bitmap.
        """#)

        DocText("Running and cancellation").docHeading(1).tocID("running")

        DocText(#"""
        `HostedVirtualCPU.run` is production `runIdleAwareCpu` over the machine's world switch. The creator state's wrong-thread, busy, canceled and enter decisions are made before the hardware is entered; each production state transition is serialized by the vCPU lock, but that lock is never held across the world switch. A wait-for-interrupt exit with no deliverable interrupt blocks the creator in a counted parking-lot sleep rather than spinning in hardware; interrupt arrival or cancellation wakes it through production state. The hardware then executes guest instructions until an architectural exit. The port converts only guest-visible exit facts into tarwin-hv's fixed `ExitRecord`: hypercall kind and immediate, MMIO access shape, system-register direction, port I/O, wait, exception, debug, shutdown and reset. Host-internal events such as maintenance or a physical host interrupt are not invented as guest ABI records.
        """#)

        DocText(#"""
        Cancellation is likewise split at the correct boundary. Production `interruptIdleAwareRun` asks the creator state whether the request is only latched, must wake a blocked creator, or must kick a running CPU; the port sets the hosted hardware cancellation latch only for the kick case. A request made before entry therefore cancels the next run before its first instruction, while a request made after guest memory has begun changing stops a real instruction stream and reports `.canceled` rather than whatever exit the instruction stream was about to produce.
        """#)

        DocText("Exact exits and guest time").docHeading(1).tocID("exits-time")

        DocText(#"""
        The exit conformance cases execute each architectural trigger rather than checking a conversion constant. An unbacked store exits as MMIO with its address, width, direction, transfer register and store data; hypercalls carry the architecture kind and immediate; system-register reads and writes preserve direction and the exposed register; port output and input on an x64 guest preserve port, width, direction and low data bits; breakpoint, exception, wait, shutdown and reset remain distinct fixed reasons. Where the architecture leaves the program counter at the trapped instruction, the case completes it explicitly through the stopped-vCPU operation before entering again. Where a hypercall architecturally advances, no such completion is fabricated.
        """#)

        DocText(#"""
        Guest time is validated as arithmetic the guest can observe. A counter read executes inside the guest, so the evidence is the value left in its register at the following shutdown exit rather than a host-side sample. The aarch64-shaped case proves wrapping offset arithmetic, movement of the underlying machine counter and stopped-vCPU reprogramming. The x64-shaped case proves fixed-point scaling before offset, exact scaled advancement and refusal of a zero multiplier. These are the same hardware facts section 23.4 gives a kernel; they are not a paravirtual clock contract.
        """#)

        DocText("Nested virtualization").docHeading(1).tocID("nested-virtualization")

        DocText(#"""
        Nested execution uses the same boundary discipline rather than a test-only guest CPU. The hosted machine implements the architectural redirection itself: a nested register identifier addresses one word of the guest hypervisor's register page, and `enterGuest` stops incomplete at a `.nestedEntry` exit. `TarwinArchHostedHV` now supplies the production hardware outer for tarwin-hv's nested engine. Its `HostedNestedOuterCPU` enters the real outer CPU while the whole coordinator runs on the corresponding machine CPU, converts each hosted exit without changing direction, width, register, value or permission evidence, and completes exactly the one pending `enterGuest` after reflection. The instruction count is the outer hardware count, so the nested-entry instruction is charged once across the outer entry, inner quantum and completion path.
        """#)

        DocText(#"""
        `HostedNestedStageTwo` and `HostedNestedMemory` expose the same bytes and stage-two table the outer guest already uses; they do not create shadow memory or a shadow translation cache. A write lookup marks the hosted table dirty before the inner access, because that access is a real guest write in the composed machine. `HostedNestedHardware` binds the inner engine to the machine's invariant counter, predictor and buffer model, physical interrupt state, direct-injection file and the outer vCPU's cancellation latch. Nested confidential attestation remains absent because the hosted unit does not admit nested confidential guests.
        """#)

        DocText(#"""
        The behavioral validation deliberately crosses the composition boundary. A real outer instruction reads the inner program counter through register-page redirection, `enterGuest` transfers control to the production nested engine, the inner hypercall writes architecture-neutral evidence back through the same stage-two memory, outer interception can leave `enterGuest` incomplete, and ordinary reflection completes it so the following outer hypercall runs once. Exact-budget validation covers the same reservation boundary that hardware observes: when no whole inner quantum remains, the nested-entry instruction remains incomplete rather than being counted or skipped speculatively.
        """#)

        DocText("Interrupt injection").docHeading(1).tocID("interrupt-injection")

        DocText(#"""
        The first injection edge is also production-owned. For an aarch64 guest, `ArmVirtualIRQ` owns architectural INTID acceptance and the choice of an empty list register; the hosted machine owns the pending/active list-register state the guest later acknowledges. Direct-injection interrupt files remain hardware objects attached to a stopped vCPU, so posting and masking can occur from any thread without copying interrupt state through the port. Message-vector routing validation now crosses the remapper boundary as well: a vector allocated to one device slot is remapped to the guest file, a message posted by that slot is delivered inside the guest without a host exit, the guest acknowledges the exact interrupt, a wrong-slot message is blocked by ownership remapping, and rerouting back to a CPU removes the guest target. x64 APIC composition and rv64 IMSIC/AIA composition remain separate architecture surfaces.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        The executable hypervisor suite now covers admission, creator ownership, extent lifetime, dirty logging, cancellation, idle waiting, injection, exact exit families, guest counter offset and scaling, remote stage-two shootdown, direct interrupt routing, paravirtual guest facilities and nested execution. The exact acceptance-key rows use the acceptance names; rows such as `hv.idle-interrupt`, `hv.interrupt-injection` and `hv.nested-virtualization` remain development wiring in this suite until the catalog names equivalent keys. Every row is still hosted development evidence: it does not execute VMX, SVM, ARMv8 virtualization or rv64 H-extension instructions on native hardware and cannot replace the section 1.4 architecture runs. Its value is that the machine, port and production tarwin-hv algorithms fail or pass together deterministically before those native runs exist.
        """#)

        DocText(#"""
        The remaining hypervisor gap is deliberately outside this port's convenience surface: complete object-layer syscall composition, all architecture-specific register banks and exit-completion register sets, in-kernel interrupt-controller composition beyond the machine remapper, device assignment, confidential-guest lifecycle and native acceptance execution. Those surfaces must consume the same production tarwin-hv implementations rather than grow parallel hosted shortcuts.
        """#)
    }
}
