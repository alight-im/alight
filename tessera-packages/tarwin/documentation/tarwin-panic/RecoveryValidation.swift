import DocKit

/// Validation matrix and evidence boundaries for the panic and recovery
/// package's probes, benchmarks and boot-set harnesses.
@DocPage(title: "Tarwin panic and recovery validation", path: "tarwin/panic/validation")
enum RecoveryValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The panic and recovery tree has several evidence levels that are easy to collapse into one another. This page names what each harness proves and what it deliberately does not prove. A green row is evidence only for the machine and boundary in that row; a missing emulator, firmware image, linker or secure-boot key is missing harness evidence, never a pass.
        """#)

        DocText("Host and scale evidence").docHeading(1).tocID("host-scale")

        DocText(#"""
        `TarwinPanicTests` and `TarwinPanicRecoveryTests` are the behavioral host suites. They prove state machines, panic-cause encoding, watchdog and lockup policy, recovery-session ordering, host wire behavior, media validation and error handling against controlled models. `DirectMapDiagnosticsTests` additionally proves the physical-map boundary arithmetic and translation rules; `BootHandoffTests` proves the recovery kernel's handoff admission surface against wire-level TBIB and memory-map fixtures, including earlier-window acceptance, outside-window rejection, direct-map truncation and deep panic-record/boot-set ownership refusals; `SecureElementEraseTests` proves canonical destruction-inventory completion, incomplete-retry ordering and separation of credential/data steps against a mailbox-wire model; `UsbLinkTests` proves CDC ACM enumeration, control acceptance/stall behavior, endpoint-halt status and feature transitions, endpoint-retiring stream loss, bounded host-controlled setup polling, ordered bulk byte-stream conversion, advertised-maximum receive-window confinement, lying-controller negative/oversized packet refusal and impossible control-count stall behavior against the device-controller contract. `PanicEntryTests` proves that the fixed assertion, allocator-corruption and lock-order invariant entries enter the panic sequence with the exact cause and image-kind semantics. They do not prove that a kernel entered, that firmware preserved memory or that a physical UART, USB controller/function or secure element carries the session.
        """#)

        DocText(#"""
        `tarwin-recovery-bench` is required scale evidence when recovery operations, scrubbing, restore, diagnostic export or recovery-link behavior changes. It grows directory counts, train sizes, panic-record sizes and serial/USB link transfers and checks cost proportionality rather than merely printing timings. Treat a constant-only test as insufficient when an operation is specified over growing media, transfers or evidence.
        """#)

        DocText(#"""
        `tarwin-panic-inspect` and `tarwin-recovery-inspect` validation belongs with exported-evidence changes. The important behavior is exactness: malformed evidence yields no partial diagnosis, canonical evidence renders through the format owners' parsers and validators, and unknown payloads remain raw hexadecimal evidence rather than being guessed. Recovery inspection covers the operation log, slot state and measurement log; panic records and kernel dumps keep their own format-owner tools.
        """#)

        DocText("Bare recovery probe").docHeading(1).tocID("bare-probe")

        DocText(#"""
        `recovery/LiveRecoveryProbe/run.sh` runs the recovery composition as machine code on emulated aarch64, x64 and rv64. It uses real serial register models, real TRFS and update logic and a host `tarwin-recover` client, but its machine memory and device block are arranged by the harness. It is closed-loop recovery evidence, not boot-set authority evidence: no tarboot verification of a recovery partition is involved. Its device block seeds a positive preserved watchdog-reset indication, and the exported revision-2 slot-state artifact must carry that exact bit; this proves propagation through the recovery program and cable, while the live panic probes remain the hardware-indication evidence.
        """#)

        DocText(#"""
        The x64 bare probe is firmware for q35. That is appropriate for a bare probe because there is no architecture-neutral raw-kernel handoff on x64, but it also means the probe does not exercise tarboot's x64 UEFI handoff. Never cite it as evidence for the recovery boot set's x64 chain.
        """#)

        DocText("SoC recovery boot-set probe").docHeading(1).tocID("soc-boot-set")

        DocText(#"""
        `recovery/RecoveryBootSet/run.sh` is the aarch64 and rv64 boot-set probe. It signs the recovery kernel into boot sets, has tarboot verify and enter them and performs the negative boot-as-slot-A check before the positive recovery session. It proves kernel entry, slot authority separation, serial recovery operations and post-mortem media state on the emulated SoC chain. The memory-resident device layout remains probe media rather than production NVMe storage.
        """#)

        DocText(#"""
        On this SoC path the boot information block carries no previous panic record. Therefore a successful export of `panic-record: the device holds none` is correct absence evidence, not panic-export evidence. Do not confuse it with the canonical panic export checked in the bare probe or in the x64 UEFI harness.
        """#)

        DocText("x64 UEFI recovery boot-set chain").docHeading(1).tocID("x64-uefi")

        DocText(#"""
        `recovery/RecoveryBootSet/run-uefi.sh` owns the x64 boot-set chain. Its required shape is exact: EDK II in secure pflash, Secure Boot keys, the platform stand-in, signed tarboot, TPM provision, a second NVMe volume holding signed `BOOT-RECOVERY`, an NVDIMM recovery device and Ctrl-R injection through QEMU's monitor. The kernel is entered by tarboot after boot services exit; it is not linked as or loaded as a UEFI application.
        """#)

        DocText(#"""
        The harness has three independently meaningful phases. The negative phase installs the recovery kernel as slot A and requires no answer after tarboot installs the kernel. The seeding phase boots the ordinary test kernel so tarboot reserves and remembers the UEFI panic-record region. The positive phase injects Ctrl-R, requires a recovery session, compares the exported panic record byte-for-byte with canonical generated evidence, repairs and restores slots, performs credentialed erase, reinstalls the erased device, restarts and validates saved device memory.
        """#)

        DocText(#"""
        The injected panic record is a deliberate emulation mechanism. It reproduces memory persistence and boot-chain provenance across a warm reset, but it does not prove that a production kernel wrote that record. Production panic-write evidence remains the live panic probes and kernel integration lanes. The harness's `Q35_LOW_MEMORY_BYTES` escape exists because QEMU, not Tarwin, defines how the contiguous `pc.ram` backing file is compacted around the low-memory hole.
        """#)

        DocText("Minimum validation for a change").docHeading(1).tocID("minimum")

        DocText(#"""
        For recovery protocol or media changes, run the focused host tests and the relevant benchmark rows. Kernel-dump inventory changes additionally require the spare-storage scale row in `KernelMemoryDumpTests`, which compares exact pinned storage with a reserve 65536 times larger and rejects construction cost that follows spare capacity rather than memory-map entries. Diagnostic-memory changes require `DirectMapDiagnosticsTests`, embedded compilation and the architecture boot-set harness affected by the map; secure-element erase changes require `SecureElementEraseTests` plus the erase-ordering host tests. Handoff-admission changes require the recovery boot-set embedded build and the architecture boot-set harness because only that harness exercises the canonical train-window and deep-ownership decision against tarboot's real handoff. Diagnostic rendering changes require `RecoveryInspectTests` and the inspection rows of `tarwin-recovery-bench`, which grow recovery and measurement logs sixteen-fold and reject superlinear cost growth. For serial framing changes, include serial-link model tests and at least one live probe when equipment exists. For recovery-kernel entry, memory-map or machine discovery changes, include the architecture's boot-set harness; for x64 that means `run-uefi.sh`, not the bare q35 probe. For panic-evidence format or validation changes, include exact export/inspection behavior and a boot harness that exercises boot-chain provenance where available.
        """#)

        DocText(#"""
        Compile or link unavailability is a boundary to report precisely. Examples are a missing `ld.lld`, absent EDK II pflash, no Secure Boot key pair, no QEMU x64 binary or a CPU/accelerator below tarboot's admission requirements. A boundary is never evidence that the unchanged parts passed.
        """#)
    }
}
