import DocKit

/// Landed Tarwin evidence supplement for 19053–19104.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 129-293.
/// The markdown original remains the canonical ledger until the DocKit pipeline
/// renders this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin coverage sequences 19053–19104", path: "tarwin/coverage/sequences-19053-19104")
enum CoverageSequence19053To19104 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Landed evidence supplement: sequences 19053–19104").docHeading(1).tocID("landed-evidence-supplement-sequences-19053-19104")

        DocText(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after sequence 19052 without changing the release-blocked status. Documentation-only folds, Tessera user-interface work, Apple-framework compatibility work under `kios/` and non-Tarwin framework or infrastructure work in the same sequence range are not listed as implementation evidence. Test-only corrections are folded only where they change what the evidence proves.
        """#)

        DocText(#"""
        Boot-chain evidence: the early-boot composition now admits the kernel image's exact measured physical extent even though TBIB revision 1 carries only its base (BO-149). Admission rewalks the same pinned memory-map bytes, requires complete piecewise reserved-memory coverage, refuses usable-memory or other-owner overlap and is one-shot. The aarch64 and rv64 direct startup drives require their physical entry inside that half-open extent before any CPU_ON or `hart_start` doorbell; x64 still enters through the separately admitted copied trampoline page. This closes direct-entry substitution evidence in host composition tests; it is not a new firmware boot result.
        """#).docListItem()

        DocText(#"""
        Loader and code-signing evidence: `tarwin-security` now has allocation-free BLAKE3-256 stream, chunk-proof and page-proof verification (SE-102). The tree proof is canonical, logarithmic in the image and exact about final chunk geometry; `blake3VerifyPage` is the page-in composition the loader's `CodeImagePager` calls. Process-image installation also proves the pinned provider resources, loader inputs and operation outputs disjoint before an image is adopted, so rollback cannot leave aliased or half-owned image memory, and the provider keeps the page-index chaining values available for later verification. The initial user-thread admission gate now requires complete process-main-thread initializers, the process system-call range, the fixed-type architecture entry in the same authenticated immutable ELF, and an independent final protection plan whose exact reservation page makes the entry present, readable and executable. These are host-validated loader and security facts; they do not yet constitute a complete signed userland launch on a booted kernel.
        """#).docListItem()

        DocText(#"""
        Architecture and platform evidence: x64 optional-machine evidence is now machine-wide rather than a single-CPU claim. CPUID/XSAVE evidence is intersected across CPUs, the common AVX10 version is the lower version and instruction, vector-length, control and security features survive only on every CPU; the live processor-admission probe exercises that publication through fixed CPUID rows rather than accidental register layout. On aarch64 QEMU the generic-watchdog probe runs the production SBSA watchdog driver against the emulated `sbsa-gwdt`: exact identification and initial state, revision-one timeout programming, enable readback, one refresh for one new dispatch, first-stage timeout evidence and refusal to service after the warning are observed on the device model. These remain QEMU/host probes, not physical CPU or watchdog acceptance.
        """#).docListItem()

        DocText(#"""
        Kernel primitive and compile-profile evidence: kcore's raw and ticket spin locks are exercised under real host-thread contention, the ticket lock's FIFO admission order is proven, and sequence-lock readers never validate a torn coupled publication. The sleeping reader-writer lock's exclusive-owner handoff now requires the prior owner token to be retired while the active writer bit still excludes successors; acquisition publishes the token with an expected-zero compare-exchange and misuse panics rather than hiding the ordering bug. `TarwinIPCKernel` sources now state the unsafe invariants and any-context annotations needed for the package's allocation-free Embedded Swift compile and section 8.1 profile gate on the three kernel targets. These are concurrency-unit and compile/profile proofs, not linked-kernel or scheduler acceptance evidence.
        """#).docListItem()

        DocText(#"""
        Device, input and storage evidence: the ACPI embedded-controller package now owns validated ECDT boot resources. `ECBootController` uses the exact command/data registers exclusively for the bounded early byte protocol, polls events before an event line exists and `finish()` ends that ownership before the namespace driver starts so a stale attachment cannot interleave commands. DeviceKit's hot-plug boundary now closes a whole batch (DV-166): an unfinished removal makes registry publication inert, the final driver answer retires supervision, applies the DeviceRoot mirror plan, installs stable-identity override policy before first match and only then emits parent-first probes; malformed addition policy fails closed without trapping already-removed hardware. The usb-serial driver covers Prolific's two- and four-port PL2533/PL2543/PL2565 bridges with per-port interface requests, vendor UART reset at open and direct rates to 24 Mbit/s, against the bridge simulation rather than hardware. PS/2 mixed typing/Consumer-key holds are now behaviorally pinned without changing the DV-167 report contract already documented. TRFS block composition admits exact device geometry before creating a partition view: the logical block must divide the 4 KiB TRFS sector, zoned media is refused because anchors and reserved extents are rewritten in place, capacity arithmetic is confined to the partition and a trailing fractional sector is not volume bytes. All remain host/simulation or composition evidence unless a QEMU row is named.
        """#).docListItem()

        DocText(#"""
        GPU user-mode queue evidence: `KMetalUserRing` implements one endpoint of the section 22.8 rules 3–7 transport; a user-mode queue pairs two such serialized single-producer/single-consumer fixed rings in charged shared memory. Geometry is trusted negotiated state rather than parsed from writable ring memory; positions never wrap, complete slots are copied before release publication, peer positions are acquired and copied into private memory before validation, a full valid ring is definite backpressure, and regression, external rewrite or impossible positions latch transport corruption for lane-owner quarantine/drain. The ring itself allocates nothing, makes no kernel call and does not ring a doorbell or raise an interrupt. This is host-tested transport behavior, not a hardware family queue or native GPU acceptance result.
        """#).docListItem()

        DocText(#"""
        Power, energy and macOS integration evidence: frequency control now has a write-observing boundary (PW-161). Accepted control-point frequencies are joined to energy accounting per CPU; in a shared-write cluster the writer observes the register write and other members observe the newest accepted shared frequency on their own apply passes, while a mismatched CPU fails accounting rather than charging the wrong run. The hosted scheduler composition can install `EnergyAccountingMachine` only with both the per-CPU run book and validated machine-wide energy model, forwarding plain scheduler behavior unchanged when no complete adapter exists. On macOS the central power host owns proactive IOKit assertions: hosted-machine continuity may prevent automatic user-idle system sleep and active scanout may prevent user-idle display dimming, without blocking lid close, explicit user sleep, low-battery sleep or thermal sleep. These are energy accounting and host power-policy integration facts, not physical power endurance or native frequency hardware evidence.
        """#).docListItem()

        DocText(#"""
        Network evidence: the multipath pipe finishes its fixed-owner-memory conversion for wire-order control and address-echo queues (NET-128). Control events are typed fixed memory, ADD_ADDR echoes are bounded and deduplicated, echo publication drops an obligation only after a subflow accepts it, and input admission reserves control/echo capacity before destructively consuming peer control evidence. A full pipe is therefore composition backpressure rather than silent loss, reordering or growth; fast-close and infinite fallback end address operation and clear stale echoes. The evidence is package behavior plus allocation-free compilation, not production kernel composition or a remote-peer interoperability result.
        """#).docListItem()

        DocText(#"""
        Debugger diagnostic evidence: mutation through the remote debug stub is gated by OB-125 memory-map evidence (OB-131). With a valid map, byte writes and breakpoint insertion outside wholly covering `ram` are refused before the first mutation; breakpoint clearing remains ungated so planted bytes can always be restored, holes, ROM/flash, straddles and wraps refuse, and contiguous RAM coverage is exact. Without a valid map the machine's own accessors remain authoritative. This improves fail-closed diagnostic behavior but is still host/protocol evidence rather than a live cross-machine debug acceptance gate.
        """#).docListItem()

        DocText(#"""
        Hosted user-mode evidence: the recurring hosted kernel conformance driver expanded from the previously documented twenty-seven cases to fifty-six fresh hosted kernel compositions at sequence 19081. The population now covers object enforcement, the IPC channel/port/ring/call/cancellation and peer-death cases, syscall dispatch origin and user-copy fault isolation, implemented scheduling and time behavior, memory, allocator, loader and security behavior populations, the boot/update behavior set and exact CPU limits, with a strict index and one capture per key. Separately, `HostProcess` can install a borrowed task-exception send right during `posix_spawn` itself, in the `EXCEPTION_DEFAULT` plus `MACH_EXCEPTION_CODES`/`ARM_THREAD_STATE64` form served by `HostExceptionPort`, so user code cannot fault before the handler exists; the launch benchmark includes this form beside unrelated live processes. Both remain `tarwin-hosted` development evidence, not native acceptance or a complete verified guest application launch path.
        """#).docListItem()

        DocText(#"""
        Release packaging and CI evidence: macOS transport materialization now closes the return path from `release.zip` or `release.dmg` to an installed release layout. The materialization commands decode into a private sibling, enforce the same canonical transport checks as the read-only validators, authenticate the exact tree under installation trust, synchronize it and rename it only after success; malformed or unauthentic input leaves no operator-visible output. Linux release validation now requires a dynamic ELF to carry exactly the platform's standard program interpreter (`/lib64/ld-linux-x86-64.so.2` or `/lib/ld-linux-aarch64.so.1`), refuses toolchain, foreign, duplicate, malformed or unreported interpreter evidence and rejects a binary with dynamic dependencies but no interpreter. Hosted boot-set verification and staging also stream member digests and the whole-archive identity digest through bounded bulk extents when the source exposes them, feeding tarboot's incremental BLAKE3 proof instead of making one source call per byte; a non-bulk source keeps the exact byte-at-a-time path, while a short or failed bulk read is refusal evidence rather than a substitute digest. These are artifact-validation facts, not proof that a release booted.
        """#).docListItem()

        DocText(#"""
        Harness evidence: the root integration gate now fails closed when a Swift test command exits green but produces no non-skipped test-case execution evidence in XCTest or xUnit accounting. A successful build or an entirely skipped suite can no longer count as a passed host gate; missing execution accounting is harness breakage of that gate. This strengthens evidence hygiene without adding a runtime verdict.
        """#).docListItem()
    }
}
