import DocKit

/// Conceptual architecture of LibTessera's native Tarwin surface.
///
/// This page is subsystem documentation, not the requirement ledger: it
/// explains how the pieces in `tessera-packages/tarwin/libtessera` fit
/// together and which invariants a change must preserve.
@DocPage(title: "LibTessera native architecture", path: "tarwin/libtessera/architecture")
enum LibTesseraArchitectureGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        LibTesseraNative is the user-mode edge of Tarwin's system-call contract. Its central rule is narrow and strict: marshal exactly the words of one kernel call, enter the gate once when a kernel entry is required, and decode exactly the words the kernel returned. Policy that belongs to the kernel must not be duplicated in the library, because two enforcement points inevitably diverge and because the kernel is the only component able to prove object identity, rights, entitlements and process state.
        """#)

        DocText(#"""
        The module is compiled in the Embedded Swift profile with allocation forbidden. Public API records are fixed-size values or borrowing views into caller-owned memory. Methods that need scratch space receive it from the caller or use fixed stack storage through `withRecord`. There are no heap-backed buffers, no existentials in the hot transport and no copy merely for convenience. Typed throws carry `TesseraError`; subsystem, flags and detail words are part of the error contract rather than diagnostic decoration.
        """#)

        DocText("Layering").docHeading(1).tocID("layering")

        DocText(#"""
        `LibTessera<Gate>` is generic over the native gate. The generated Tarwin backend supplies call numbers and the instruction-specific register sequence. `NativeHardwareGate` is the unprivileged-machine gate; test gates count entries and route words into the kernel's own providers. This separation is intentional evidence hygiene: a host test can prove that LibTessera's word order is accepted by the production decoder without claiming that the host test is a booted kernel.
        """#)

        DocText(#"""
        Above the gate, one file owns one domain. Objects and events, ports and rings, memory, threads, time, channels, tasks, namespaces, grants, networking, streams, devices, power, randomness, tracing, probes, the hypervisor and diagnostics each keep their public records beside the calls that exchange them. Train-private resource calls are present because a thread outside LibTessera may never make a system call, but they are explicitly documented as resource-holder interfaces rather than public application conveniences.
        """#)

        DocText(#"""
        Nothing in the package imports a K framework. Portable platform names remain the Apple/module names required by the workspace rules; the Tarwin surface itself is implemented against `TarwinABI`, `LibTesseraTarwin`, kernel-owned wire packages and fixed memory. The only assembly is the single architectural counter instruction in `LibTesseraCounter`, one ordered instruction per instruction set.
        """#)

        DocText("Kernel judgment and client judgment").docHeading(1).tocID("kernel-judgment-and-client-judgment")

        DocText(#"""
        LibTessera validates only facts the caller owns: malformed wire input, impossible record shapes, non-canonical padding, invalid UTF-8 in fields declared as String, oversized buffers, counts that cannot fit their wire width and arguments whose local shape can never be meaningful. It does not pre-decide object lifetime, handle rights, job policy, entitlement admission, address-space policy or scheduling admission. In particular writable-or-executable memory is passed to the kernel exactly as requested so the kernel can apply the `tessera.jit` entitlement rule and mint the audit reference a policy refusal carries.
        """#)

        DocText(#"""
        This boundary has two consequences. First, a local refusal must be genuinely local: it must not consume handles, mutate a request, or enter the gate. Second, a kernel refusal must not be reinterpreted into a different error class. Tests therefore count gate entries as well as results; local validation is evidence only when it is shown not to trap.
        """#)

        DocText("Shared pages and no-trap fast paths").docHeading(1).tocID("shared-pages")

        DocText(#"""
        Several LibTessera operations are memory protocols rather than system calls. `Time.read` uses the time page and architectural counter for Monotonic, Boottime and Realtime once the time service has published usable parameters. `Random.fill` uses a per-thread generator reseeded only when the generation page proves a new virtual-machine generation. `System.info` has a read-only shared-page form, and its raw topic records expose typed architecture, backend, device-class and form-factor interpretations without erasing unknown future values. Port completion rings are read and written in mapped memory, with `Port.enter` reserved for ring consumption and sleeping. Trace events are appended to a per-thread ring without entering the kernel. Performance samples are drained from the session's kernel-backed `TPSR` byte ring with the same rule: copy and validate before delivery, then release tail, never enter the kernel per record.
        """#)

        DocText(#"""
        These fast paths are not caches of a syscall result. They are independent wire protocols with sequence words, generation validation, exact endianness and explicit unavailable states. A half-published page must never be consumed, a suspended clock must not be invented locally, and a disabled trace category must do no clock or ring work. Where the shared page is absent the API either throws the exact contract error or falls back only when the specification permits that fallback.
        """#)

        DocText("Composition surfaces").docHeading(1).tocID("composition-surfaces")

        DocText(#"""
        Some requirements are deliberately composed in LibTessera rather than being one kernel primitive. Thread creation is the largest example: the library reserves a guard, stack, separation page and TLS/control area; creates backing memory; maps exact fixed ranges; copies each static TLS template; writes the thread control block; creates and starts the thread; then reclaims the whole reservation only after the kernel proves termination. `threadRuntime(stackProtector:images:)` constructs the process-wide runtime from the kernel's own Machine and Limits records so page size and default stack size are never hard-coded, while `ThreadPointerSide.native` supplies the one architecture-fixed TLS layout fact at compile time.
        """#)

        DocText(#"""
        Startup is another composition. The bootstrap channel message is read through the ordinary channel call and validated as the exact TSRT record. Launch memory and entitlement memory are discovered through generic object information, copied into caller storage and exposed only through strict borrowing views. The library does not turn these records into allocating strings or arrays; the caller keeps both backing storage and lifetime explicit.
        """#)

        DocText("Memory objects and address space").docHeading(1).tocID("memory-address-space")

        DocText(#"""
        A Memory object and a mapping are separate capability objects in the contract even though the second is not handle-shaped. Object creation, resizing, slicing and byte copies act through the Memory handle; mapping, unmapping, protection, commit and decommit act on page-aligned extents of the caller's address space. A slice either aliases its parent or snapshots it copy-on-write. A mapping carries the authority checked when it was made, so changing protection later cannot widen rights the original handle did not carry.
        """#)

        DocText(#"""
        Memory wire-shape validation is deliberately narrow. Tarwin's smallest target page is 4 KiB and aarch64 uses 16 KiB, so only extents that cannot be whole pages on any target are invalid before the gate. A 4 KiB extent on a 16 KiB machine still enters the kernel, as do object bounds, handle validity, placement, occupancy, quota, backing, entitlement and resource pressure. Unknown MemoryOptions or MapOptions bits, zero-length extents, overflowing ranges and write-only or execute-only protection shapes can never succeed and do not trap. Combinations containing write and execute are the LT-069 exception: they enter the kernel because only the kernel can apply the JIT entitlement policy and mint the audit reference of the refusal.
        """#)

        DocText(#"""
        Reservations are the only placement composition. `memoryReserve` takes explicit nonzero power-of-two alignment, and a nonzero dynamic hint is the lowest byte the caller accepts rather than an exact address. With Fixed the hint is exact, must be page aligned and must already lie inside a reservation. LibTessera passes hints unchanged apart from refusing shapes that cannot fit; it never chooses an address itself, preserving the kernel's randomized placement and collision diagnosis.
        """#)

        DocText(#"""
        Device memory follows the same authority split. Write-combining is a cache policy ordinary memory may use, while uncached and device translation attributes require device-backed objects. The `.device` case is part of the Tarwin memory surface even though only drivers can use it successfully. LibTessera transmits it exactly and leaves entitlement, object kind, first-mapping state and translation-attribute revocation to the kernel; it does not pre-refuse a driver operation merely because ordinary applications normally lack the entitlement.
        """#)

        DocText("Evidence rule").docHeading(1).tocID("evidence-rule")

        DocText(#"""
        Host tests that enter production kernel decoders are strong parity evidence for word order, wire shape, error propagation and state-machine behavior. They are still host evidence. The target probe is the stronger evidence class for unprivileged trap entry, but it covers only the calls it composes. Documentation and test names must preserve that distinction rather than describing host decoder tests as native acceptance.
        """#)
    }
}
