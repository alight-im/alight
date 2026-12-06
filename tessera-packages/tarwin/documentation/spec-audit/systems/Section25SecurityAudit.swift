import DocKit

/// Specification audit for §25, Security. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 28313–29104.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§25 Security — Partial", path: "tarwin/spec-audit/systems/25-security")
enum Section25SecurityAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 28313–29104. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "28313-29104")
            .docAttribute("audit-source-sha256", "681f2b8543a68b2608facf9f7abf633e82a1dda6b51ab3a481f7cee3d5421058")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the changes of 16166, 16173, 16186 and 16201; read, not
          run), §25.2 and §25.3. Protected-memory ports now distinguish a failed open
          from proof that the opening mechanism is closed: settling withdrawal runs
          while the failing CPU is still masked, an uncertain alias or key is marked
          fatal, interrupts are not restored beside it, and the exact outcome becomes
          the close failure rather than a retryable open refusal. Hosted supplemental
          conformance now exercises user-memory enforcement, control-flow/pointer
          authentication, shadow-stack disposition and speculation barriers as machine
          mechanisms. Image production and tarboot signing policy also fail closed on
          metadata and option allowances. These do not complete target security-suite
          acceptance. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "28315-28325")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15945, 16007, 16118 and 16145; read, not
          run), §25.3 and §25.6. Verified-probe sealing now synchronizes instruction
          fetch before writable-to-executable publication and treats verification
          storage as untrusted input rather than a safe side copy. Live PCR validation
          uses one exact TPM2_PCR_Read selection for SHA-256 PCRs 8 through 12,
          validates the complete response shape and binds the allocation-free
          measurement state into the hosted attestation-service adapter (SE-071).
          On-target security conformance cases expanded, and the tarboot TCG
          developer-mode measurement test was corrected. No production measured-boot
          chain or physical TPM acceptance is claimed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "28327-28336")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15768, SE-070; read, not run),
          §25.2.1. `tarwin-security/hosted` now composes the protection-key
          form of the gated writer as `HostedKeyedProtectedData`:
          `HostedProtectionKey` conforms to `ProtectionKeyHardware`, stores pass
          through `HostedKeyedMemory` so writes outside the gate fault instead
          of touching a hidden writable mapping, the port keeps the
          one-open-page-per-CPU discipline, and `closeKeyOnCurrentCPU` is the
          per-CPU start-path transition after which the initially open hosted
          register protects. Tests cover the protocol boundary, gated
          image-state writes, outside-gate faults and whole translation-table
          pages. This is hosted fault-model evidence; no linked kernel installs
          the port. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "28338-28349")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15781, LT-069; read, not run),
          §25.3 and §7.4. `LibTesseraNative` no longer pre-refuses a
          writable-or-executable protection request: `memoryMap` and
          `memoryProtect` validate only caller-owned shape facts and enter the
          kernel with the requested protection, leaving the `tessera.jit`
          entitlement decision and the audit reference of a `NotEntitled`
          failure to the kernel (`libtessera/Sources/LibTesseraNative/Memory.swift`).
          This corrects the client boundary; it does not itself implement the
          kernel entitlement check. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "28351-28359")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15684; read, not run), §25.
          Attestation evidence deepens: PCR word-storage comparison,
          scale-ratio benchmarks and multi-epoch verification tests
          (`tarwin-security/attest/Sources/TarwinAttest/PCRs.swift`,
          `Tests/TarwinAttestTests/AttestationBenchmarkTests.swift`,
          `MeasuredBootVerificationTests.swift`). Host tests only. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "28361-28367")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15375; read, not run), §25.1 and
          §6.4. `tarwin-security/attest` verifies measured boot as ordered
          evidence: PCRs 8 through 12 accept only their assigned measurements,
          boot-set/configuration events are unique and ordered, developer mode
          is explicit, PCR 10/11 chains count early processes and snapshots
          exactly, soft reboot starts a new epoch, malformed trailing bytes
          invalidate the log and live PCR comparison is fail-closed
          (`tarwin-security/attest/Sources/TarwinAttest/BootMeasurementVerification.swift:1`
          to `:37`, `:76` onward). `verifyTarbootMeasurementHandoff` is a
          module-originated proof accepting no kernel measurement before handoff
          (`AttestationState.swift:91` to `:157`). No production boot-chain
          caller was found. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "28369-28380")

        DocMarkdown(#"""
        Folded at 14948 (the change of 14926; read, not run): page-table entry
          validation (`tarwin-security/Sources/TarwinSecurity/PageTableEntryValidation.swift`)
          now decodes AArch64 UXN as user access — an executable-at-user check
          rather than a separate bit — correcting what §25.3's W^X enforcement
          admits in a translation. Read at title and path only in this round; the
          entry is refined when section 25 is next re-read. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "28382-28387")

        DocMarkdown(#"""
        Folded at 14905 (the change of 14804, AC-048; read, not run): the
          conformance acceptance collection now seals the behavior health of the
          `security.capability-only` guest case in the strict collection-bound
          shape (header `tarwin-security-health` v1, one `security-behavior` row,
          exact terminator, raw observations;
          `conformance/Sources/Acceptance/SecurityHealth.swift`), so the
          capability-only admission evidence of §25.3 is a machine-checkable
          completion claim. The substance of the admission predicate is unchanged
          and the standing gaps — no kernel composition names the protected data,
          the trust store, the keyring or the boot information's security byte —
          are unaffected. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "28389-28399")

        DocMarkdown(#"""
        Folded at 14593 (the change of 14571, SE-067; read, not run), §25.1
          rule 1 and §25.9. The conformance guest gains `security.capability-only`
          on each machine (`conformance/guest/Sources/GuestCases/Security.swift:41`
          to `:132`): the production `sandboxAccessVerdict` admits a live handle
          with the required family and rights, denies user identifiers, groups,
          superuser, global file namespace, global network access, process
          identifiers and shared mutable kernel state as authority, and refuses
          malformed requests, unresolved objects, rights escapes, wrong object
          families and insufficient rights. The strict health capture is
          `tarwin-security-health` and `conformance/check-security-guest.sh`
          scores the case. As its own comments state, this is architecture-independent
          admission-predicate evidence only: it does not emulate a user process or
          prove page-table, keyring, attestation or control-flow enforcement. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "28402-28415")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13330 and 13394, GP-073; section 22's
          entry records the passed parity and driver tests), §25.4. The seven KMetal
          operation entitlements are exact individual signed names, not a wildcard
          prefix; canonical translation maps them to bits 32 through 38 and exact
          queries intersect the signed set with the job ceiling. The audit's own
          specification correction at 13548 removed the leftover `tessera.kmetal.*`
          shorthand from §9.5. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "28417-28423")

        DocMarkdown(#"""
        §25.2: gated writer `tarwin-security/Sources/TarwinSecurity/GatedWriter.swift:2`;
          record layouts and write invariants for code-signing state, entitlement
          records and rights of resources
          `tarwin-security/Sources/TarwinSecurity/ProtectedRecords.swift` (SE-049);
          page-in against a protected code-signing record
          `tarwin-loader/Sources/TarwinLoader/ProtectedCodeSigningState.swift` (LD-120);
          PKS access `tarwin-arch-x64/Sources/TarwinArchX64/ArchitecturalPrimitives.swift:71`.
          Since 2547 the hosted machine has the architecture's pieces of §25.2.1:
          `HostedProtectedMemory`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ProtectedMemory.swift:61`),
          pages the kernel sees read-only, changed only through the calling CPU's
          one-page writable alias with interrupts masked. Since 2573 they are
          composed with the gate: `HostedProtectedData`
          (`tarwin-security/hosted/Sources/TarwinSecurityHosted/ProtectedData.swift`,
          SE-058) keeps the code-signing table, the entitlement table and the
          resource directory in such pages, with one `GatedWriter` per CPU and
          stores from several CPUs ordered; its tests run image lifetimes,
          entitlement narrowing, the directory seal and stores from four CPUs at
          once, and check that the host refuses a write to the pages outside the
          gate. Page-in of signed code runs against those records in
          `tarwin-loader/hosted/TarwinLoaderProtected` (`HostedProtectedData.pageIn`,
          LD-123), tested from four CPUs with one handed a modified page.
          `HostedImageLoader(space:cache:codeSigning:)` (LD-124) names every image
          it loads in those records, maps only executable bytes that page-in
          prepared, and unloads the instance when the last loader holding it is
          closed (`ProtectedLoadTests`, `ProtectedLoadBenchmarks`). It pages an
          image's code in once, when the instance is made, since the hosted loader
          maps eagerly and keeps the pages resident. The composition itself is
          machine-generic and can enter a kernel image: `KernelProtectedData<Port>`
          (`tarwin-security/security-kernel/Sources/TarwinSecurityKernel/ProtectedData.swift`,
          SE-059) over a `ProtectedMemoryPort`, allocation-free Embedded Swift for
          the three targets (`security-kernel/check-embedded.sh`);
          `HostedProtectedData` is that type over the hosted port. Page-in and
          image naming over it are in
          `tarwin-loader/loader-kernel/Sources/TarwinLoaderKernel/ProtectedPageIn.swift`
          (LD-125), and `recordProcess`
          (`loader-kernel/Sources/TarwinLoaderKernel/ProcessEntitlements.swift`,
          LD-126) stores the entitlements the loader admitted as the process's
          protected record and returns the word process creation takes. Not yet
          composed: the linked kernel constructs no `KernelProtectedData`. The
          ports for real hardware exist (SE-060): the per-CPU alias and the
          protection key in
          `tarwin-security/security-kernel/Sources/TarwinSecurityKernel/HardwarePorts.swift`,
          their instructions in `tarwin-security/ports` (alias on the three ISAs,
          PKS on x64), run on QEMU by the `security-protected-data` suite of
          `tarwin-security/tests/SecurityExecutionProbe` (alias on aarch64, x64
          and rv64; key on x64). Arm permission overlays are not used: the
          aarch64 package keeps POE off. No kernel image builds a port. Also,
          no process-creation path calls `recordProcess` or
          `KernelProtectedData.prepareProcess` (LD-127), and the hosted kernel
          (`tessera/build/tarwin-hosted`) does not construct the protected data
          and still uses `HostedImageLoader(space:cache:)`, which maps verified
          segments without it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "28425-28477")

        DocMarkdown(#"""
        Folded at 5046 (AH-049, the change of 5006; read, tests not run),
          §25.2 and §25.2.1 ("with FEAT_S1POE permission overlays where
          present", "with PKS where present"): the hosted machine has
          protection keys
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ProtectionKeys.swift`).
          `installProtectionKeys(count:)` (`:96`) gives a machine 2 to 16 keys
          once; each CPU has a register of two bits a key that only it loads
          and obeys; `HostedKeyedMemory` (`:158`) is pages under one key, read
          through a view that is always read-only and written only through
          `store`, which checks the calling CPU's register, so the cost of a
          gated write does not grow with the memory under the key; and
          `HostedProtectionKey` (`:244`) has the members of
          `ProtectionKeyHardware`
          (`tarwin-security/security-kernel/Sources/TarwinSecurityKernel/HardwarePorts.swift:166`),
          which a test of the package asserts by a protocol of the same shape
          (`Tests/TarwinArchHostedMachineTests/ProtectionKeyTests.swift:10`,
          eight tests). **Gap:** nothing outside `tarwin-arch-hosted` names
          `HostedProtectionKey`, `HostedKeyedMemory` or
          `installProtectionKeys`; `tarwin-arch-hosted` does not depend on
          `tarwin-security`, so the type does not conform to
          `ProtectionKeyHardware` and no source makes it a port of
          `KernelProtectedData`. The gaps above stand: no kernel, hosted or
          linked, constructs the protected data.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "28478-28500")

        DocMarkdown(#"""
        §25.3: page-in verification
          `tarwin-loader/Sources/TarwinLoader/NativeCodeFaultState.swift:23`;
          revocation `tarwin-security/Sources/TarwinSecurity/Revocation.swift:1`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "28501-28503")

        DocMarkdown(#"""
        Corrected at 2839 (TW-038): §25.4 now lists `tessera.power.wake` and
          `tessera.power.wakelock`. The kernel checked both without the list
          having them: the `Wake` option of `Timer.set`
          (`tarwin-ipc/Sources/TarwinIPCObservers/TimerObjects.swift:401`),
          `Power.scheduleWake` and a `Cpu` or `Network` `WakeLock.acquire`
          (`tarwin-power/Sources/TarwinPower/PowerCalls.swift:202`, `:152`;
          PW-033, PW-035). Since SE-061 `kernelEntitlementTranslation`
          (`tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift`)
          gives the two names bits 10 and 11, the object layer's mask carries
          them (`tarwin-object/Sources/TarwinObject/Entitlements.swift`
          `powerWake`, `powerWakeLock`), and the decisions are
          `wakeSourcePermitted` and `systemWakeLockPermitted`
          (`tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift`).
          **Gap:** nothing calls the two decisions: `PowerCallHost.holds` and
          `TimerCaller.wakeEntitled` are still answered only by test hosts and by
          a flag of the hosted kernel that nothing but a test sets
          (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Storage.swift:60`);
          this is gap (1) of the next entry.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "28504-28521")

        DocMarkdown(#"""
        §25.4 by entitlement, read at 2494: the signed note becomes a mask in
          `kernelEntitlementTranslation`
          (`tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift`,
          SE-054), one table for every kernel-enforced name: either realtime
          spelling sets the `Deadline` bit (TW-025), `tessera.driver` sets bit 8,
          and `tessera.network.raw` sets bit 9 in a system-profile image and
          refuses any other image that names it (TW-029). The loader returns that
          mask from execution admission
          (`tarwin-loader/Sources/TarwinLoader/ExecutionAdmission.swift`
          `LoaderExecutionAdmission.admitted`, LD-121). The decisions are
          `deadlineSchedulingPermitted`, `virtualMachineCreationPermitted`,
          `extendedMemoryFootprintLimitPermitted` and
          `driverMemoryOperationPermitted` (`EntitlementOperations.swift`),
          `networkEndpointCreationPermitted` (`SandboxAuthority.swift`) and the
          Ember query `emberEntitlementGranted` (`CanonicalEntitlements.swift`).
          The intersection with the job ceiling (§9.5) is
          `tarwin-object/Sources/TarwinObject/Entitlements.swift:43`.
          **Gaps.** (1) No kernel composition passes the admitted mask on: the
          packages that enforce an entitlement read a word from their call
          context (`callerEntitlements()` in
          `tarwin-mm/Sources/TarwinMM/MemoryCalls.swift:32` and
          `tarwin-net/Sources/TarwinNet/EndpointCalls.swift:14`, a flag in
          `tarwin-hv/Sources/TarwinHV/Guest.swift:80` and
          `tarwin-sched/Sources/TarwinSched/BootstrapCPU.swift:625`), and process
          creation does not fill that word from `LoaderExecutionAdmission`. The
          hosted kernel answers from the launch request's string set
          (`tessera/build/tarwin-hosted/Sources/TarwindKernel/EndpointRegistration.swift:16`,
          `MemoryObjects.swift:152`), not from the image. (2) The bit assignment
          is written twice, in `TarwinObject/Entitlements.swift:4` and in
          `TarwinSecurity/CodeImage.swift:72`. They agree on bits 0 to 11, and
          `tarwin-security/tests/EntitlementParityTests` holds them together:
          each governed name, translated from a signed note, passes the object
          layer's check for its own authority and no other. (3) TW-032 (2524),
          `tessera.driver` "granted only to images of profile `system` or
          `driver`", is implemented since SE-055: `kernelEntitlementPermitted`
          (`tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift:382`)
          refuses whole a signed note that names it in an image of another
          profile, and `LoaderExecutionAdmission` refuses the image (tests
          `testDriverEntitlementIsReadOnlyFromSystemAndDriverImages`,
          `testDriverClaimAdmitsOnlySystemAndDriverImages`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "28522-28561")

        DocMarkdown(#"""
        §25.5: installation kind, developer mode and debug image in the
          attestation statement
          `tarwin-security/Sources/TarwinSecurityService/Attestation.swift:36`,
          `AttestationTranscript.swift:123`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "28562-28565")

        DocMarkdown(#"""
        §25.6: `tarwin-security/Sources/TarwinSecurityService/TpmAttestationQuote.swift:203`;
          DICE certificate chain `tarwin-security/Sources/TarwinSecurity/DiceAttestation.swift:1`.
          §25.7: key objects `tarwin-security/Sources/TarwinSecurity/Keys.swift:14`;
          in-kernel keyring and its operations
          `tarwin-security/Sources/TarwinSecurity/Keyring.swift:60`.
          ML-DSA-65 key generation and signing for kernel-held keys
          `tarwin-security/Sources/TarwinSecurity/MLDSA65Signing.swift:1`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "28566-28572")

        DocMarkdown(#"""
        §25.8: prediction barrier on process switch
          `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:431`.
          The model table's class half `tarwin-security/Sources/TarwinSecurity/CpuMitigationTable.swift`
          covers every model the aarch64 and x64 entry-sequence halves know
          (SE-050), held together by
          `conformance/tests/SecurityConformanceTests/SpeculationModels.swift`.
          Machine-wide admission against the table
          `tarwin-security/Sources/TarwinSecurity/SpeculationAdmission.swift`
          (SE-051; no boot path calls it yet). At 2523 the hosted machine models
          the predictor state and the same boundaries (AH-023,
          `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Speculation.swift`:
          `hostedSpeculationAdmission` `:103`, `admitSpeculation` `:154`,
          `crossProcessBoundary` `:223`; the entry mitigation is applied in
          `takeException` on entries from user mode). **Gap:** none of the three
          is called outside `tarwin-arch-hosted`; the hosted kernel
          (`tessera/build/tarwin-hosted`) admits no CPU and takes no barrier
          between jobs.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "28573-28589")

        DocMarkdown(#"""
        §25.2, §34.1 "Security" on target:
          `tarwin-security/tests/SecurityExecutionProbe/run.sh` runs the freestanding
          security module in a bare-metal guest for each ISA with the hardware
          controls on: kernel access to and execution of user pages, the
          `UserCopyGate` window, and page-table edits through `GatedWriter` against
          tables the hardware is walking, on all three; forged return address,
          mid-function indirect branch and code-pointer substitution on aarch64
          only. On x64 and rv64 those three report `not-run` (QEMU has no CET,
          Zicfiss or Zicfilp). It also installs the stack guard through
          `installKernelStackGuard` and overruns a protected frame, which reaches
          the runtime's `__stack_chk_fail` on all three; the failure entry there is
          the probe's, not the panic package's.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "28590-28601")

        DocMarkdown(#"""
        §25.8 "no kernel data accessed speculatively from user-controlled indices
          without masking": the mask
          `tarwin-security/Sources/TarwinSecurity/SpeculativeIndex.swift` (SE-052),
          held to straight-line code on the three targets by
          `tarwin-security/check-speculation-index-embedded.sh`. It is applied to the
          keyring's slots (`tarwin-security/Sources/TarwinSecurity/Keyring.swift`
          `index(of:)`) and the resource-rights directory
          (`tarwin-security/Sources/TarwinSecurity/ProtectedRecords.swift`
          `firstWord(ofSlot:)`). No other kernel package calls it: handle tables,
          syscall dispatch, descriptor and port tables and every other read indexed
          by a value from user space are still unmasked, and nothing lists those
          reads or checks that each is masked.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "28602-28613")

        DocMarkdown(#"""
        §34.1 "speculative-execution test suites per CPU model":
          `tarwin-security/tests/SpeculationExecutionProbe/run.sh` (SE-053) runs on
          an x64 host's own CPU under KVM: the model has a mitigation-table row,
          admission refuses it without index masking, a bounds-check-bypass attack
          recovers a secret through an unmasked table read and nothing through the
          masked one, and (SE-062) a branch-target injection across a switch
          recovers a secret from a victim whose switch did nothing and nothing from
          one whose switch wrote the prediction barrier. One model per run
          (observed here: Intel family 6 model 94: 16 of 16 bytes without the
          barrier, none with it); no run on any other supported model, none on
          aarch64 or rv64, and no attack on the user-to-kernel, return,
          store-bypass, guest or sibling-thread classes. When a control attack is
          not observable the case is `not-run`. **Gap:** under KVM on that machine
          a write of zero to `IA32_PRED_CMD` ends the attack as the barrier does
          (the row is `not-attributed`), so the barrier bit has not been told apart
          from the hypervisor exit that carries it; and attacker and victim are two
          uses of one branch in one guest, not two processes switched by the
          kernel.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "28614-28631")

        DocMarkdown(#"""
        Gaps: no kernel path yet keeps its state in the protected records of
          §25.2: process start does not allocate a code-signing or entitlement
          record, and `tarwin-object`'s `ResourceDirectory` and entitlement masks
          are ordinary kernel memory; §25.8 "Core scheduling: SMT siblings run threads of the same job or
          idle" exists as scheduler code that no kernel runs (`SchedulerCoreTopologyBuild.build`, `tarwin-sched/Sources/TarwinSched/CoreTopology.swift:92`, is called only from its tests; see §12); the stack protector of §25.2 has a
          runtime and a build gate
          (`tarwin-security/stack-protector/StackProtectorRuntime.swift`,
          `tarwin-security/check-stack-protector-embedded.sh`). The linked kernel
          seeds `__stack_chk_guard` from the boot seed before any protected frame
          returns (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift`
          `bootstrapAtPhysicalPlacement`, IM-014) and its build does not disable
          the protector, but its `__stack_chk_fail` halts the processor instead of
          raising the `TARWIN-P` panic of §30.1, it does not go through
          `installKernelStackGuard`, and the panic package does not define
          `tarwin_stack_check_failed`; the probe and guest build scripts still pass
          `-Xfrontend -disable-stack-protector` (for example
          `conformance/e2e/build-guest.sh`). Since 2550 the linked kernel has
          forward-edge protection of its own code (IM-016; what remains is under
          §13.14 above: rv64 enabling, x64 not run), but x64 supervisor shadow
          stacks are still not activated (its README), against §25.2; the compile-service role of §25.3 rule 1 is
          not wired into process start (see §7).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "28632-28652")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 3633. Searches were
          made in the sources (not the tests, the fuzz targets, the probes or
          `conformance/`) of every package and of `tessera/build`. Changes of
          fact against the entries above:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "28654-28657")

        DocMarkdown(#"""
        §25.2, row "Heap and stack safety" ("stack protector"): the last
            entry above is out of date. The linked kernel's `__stack_chk_fail`
            (`tessera/build/tarwin-kernel/Sources/TarwinKernelAsm/Platform.S:84`,
            `:169`, and the rv64 routine after `:244`) no longer halts: it moves
            to the image's boot thread stack and enters
            `tarwin_stack_check_failed`, which `tarwin-panic` now defines
            (`tarwin-panic/Sources/TarwinPanicEntry/PanicEntry.swift:328`) as
            the `TARWIN-P0003` panic of TW-028 (section 30 above has the run).
            What stands: the guard is seeded by the kernel's bootstrap and not
            through `installKernelStackGuard`, which has no caller outside
            `tarwin-security/stack-protector`; and 64 build scripts of probes, guests
            and firmware stages still pass `-disable-stack-protector` (among
            them
            `conformance/e2e/build-guest.sh`, `conformance/guest/build.sh`,
            `tarboot/soc/build.sh` and `libtessera/Tests/embedded.sh`), so the
            conformance guest and tarboot's SoC stage run without it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "28658-28673")

        DocMarkdown(#"""
        §25.2.1 and §25.4: `KernelProtectedData` is still constructed only
            by `HostedProtectedData`
            (`tarwin-security/hosted/Sources/TarwinSecurityHosted/ProtectedData.swift`);
            neither `tessera/build/tarwin-kernel` nor
            `tessera/build/tarwin-hosted` names either type. Process creation
            has moved: `Process.create` in the kernel call context
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/ProcessCreation.swift:187`)
            asks its machine to load the executable through
            `ProcessLaunchMachine.prepareProcess` (`:61`) and gives the new
            process the executable's signed entitlements narrowed by the
            request (`image.executableEntitlements & request.entitlements`,
            `:202`). So gap (1) of the §25.4 entry is now a missing conformer:
            the one `ProcessLaunchMachine` is the test host
            (`tarwin-syscall/providers/Tests/TarwinCallKernelTests/Host.swift:502`),
            and nothing joins that boundary to the loader's
            `KernelProtectedData.prepareProcess`
            (`tarwin-loader/loader-kernel/Sources/TarwinLoaderKernel/ImageInstance.swift:189`).
            Its caller is now the loader's `KernelProtectedData.launchExecutable`
            (`tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageProcessLaunch.swift`,
            LD-137), which a `ProcessLaunchMachine` conformer would call; no
            conformer in a kernel composition does yet.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "28674-28694")

        DocMarkdown(#"""
        §25.4, the decisions: `deadlineSchedulingPermitted`,
            `virtualMachineCreationPermitted`,
            `extendedMemoryFootprintLimitPermitted`,
            `driverMemoryOperationPermitted`, `wakeSourcePermitted`,
            `systemWakeLockPermitted`, `networkEndpointCreationPermitted` and
            `emberEntitlementGranted` are each named by one source file, the
            one that defines it. Every enforcing package still reads a word or
            a flag from its own call context. The hosted kernel's wake
            entitlement is `process.hasPowerWakeGrant`
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/TimerIntegration.swift:70`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "28695-28704")

        DocMarkdown(#"""
        §25.3 rule 3, the trust-store table, was not cited above: it is
            `signerPermitted`
            (`tarwin-security/Sources/TarwinSecurity/Trust.swift:21`), by role
            (`release`, `device`, `developer`, `enrolledPlatform`) and purpose,
            with "valid at most 182 days" at `:39` and, for the certificate
            itself, in `tarboot/Sources/Tarboot/Signing/CertificateChain.swift:316`,
            and the user-enrolled key limited to boot sets and system images on
            a standard installation at `:43`.
            The store those rules are asked of at a load is `ImageTrustStore`
            inside `KernelImageTrust`
            (`tarwin-loader/Sources/TarwinLoader/KernelImageTrust.swift`,
            LD-146), which also refuses a revocation member that forgets a
            revocation (rule 4); no kernel image owns one yet.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "28705-28717")

        DocMarkdown(#"""
        §25.8 "without masking": `speculationSafeIndex` has a third user,
            the protected record tables
            (`tarwin-security/Sources/TarwinSecurity/ProtectedRecordTables.swift:140`,
            `:270`), with the keyring (`Keyring.swift:94`) and the resource
            directory (`ProtectedRecords.swift:323`). No package outside
            `tarwin-security` calls it, as before. The three hosted speculation
            functions are still named only in `tarwin-arch-hosted`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "28718-28724")

        DocMarkdown(#"""
        **Gap, §25.6 and §25.7, new in this reading.** §25.7 has "Keys are
            kernel key objects that are never exported in clear" and
            "Cryptographic operations with key objects run in the kernel (or in
            the secure element when it holds the key), and their results, never
            the keys, are returned"; §25.6 has "Applications request attestation
            through LibTessera". The keys exist as `KernelKey`
            (`tarwin-security/Sources/TarwinSecurity/Keys.swift`) over the
            slots of `KernelKeyring` (`Keyring.swift:62`: install, generate,
            derive, wrap, unwrap, lock, unlock, authenticate, sign), and the
            statement in the module `TarwinSecurityService`
            (`tarwin-security/Sources/TarwinSecurityService/Attestation.swift:57`,
            `AttestationTranscript.swift`, `DiceAttestationQuote.swift`,
            `TpmAttestationQuote.swift`), which no source outside
            `tarwin-security` imports. Nothing can reach either from a
            process: no source constructs a `KernelKeyring` outside tests; the
            call table (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift`)
            has no call whose name holds key, attestation, security or seal;
            `tarwin-object` has no key kind; and LibTessera's sources name
            attestation only as a field of the system diagnostics
            (`libtessera/Sources/LibTesseraNative/Diagnostics.swift:43`). The
            specification gives them no way either: open question 25.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "28725-28745")

        DocMarkdown(#"""
        Everything else in the entries above was searched again and stands:
            no boot path admits a CPU against the mitigation table, no kernel
            runs core scheduling, x64 supervisor shadow stacks are not activated
            (`tessera/build/tarwin-kernel/README.md:91`), and the compile-service
            role (`tarwin-security/Sources/TarwinSecurity/CompileService.swift`)
            is named outside that file only by `ExecutableMappings.swift` and
            `Trust.swift` of the same module.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "28746-28752")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 10377 (sources only:
          the 2,137 `.swift`, `.S`, `.c` and `.h` files of `tarwin` and
          `tessera/build` outside tests, fuzz targets, probes, benchmarks and
          `conformance/`). The status stays Partial. What changed since 3633,
          what stands, and what is new:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "28753-28757")

        DocMarkdown(#"""
        §25.8, changed: the statement of 3633 above that "no boot path
            admits a CPU against the mitigation table" no longer holds for two
            targets of the linked kernel. On aarch64 `archInstallTraps` admits
            the boot processor with `armSpeculationAdmission(midr:pfr0:mmfr1:
            isar2:firmware:)` and writes the answer into the per-CPU exception
            word (`tessera/build/tarwin-kernel/Sources/TarwinKernel/
            ArchAarch64.swift:145`, `:154`); on x64 it reads the evidence,
            admits with `x64SpeculationAdmission` and applies the plan
            (`ArchX64.swift:148-153`, `:163`); a refused processor does not
            come up (IM-015). This is §25.8's "a CPU model with no entry is
            treated as unsupported" in a running kernel for the first time
            (`tessera/build/tarwin-kernel/README.md:91-96`: QEMU's emulated x64
            processors enumerate no IBRS, are refused, and `boot-check.sh x64`
            passes only on a host processor). Four limits remain:
            1. The table consulted is the architecture package's
               (`ArmSpeculationModelTable`, `tarwin-arch-aarch64/Sources/
               TarwinArchAarch64/Speculation.swift:204-227`), not the security
               package's: `bootSpeculationAdmission` and `CpuMitigationTable`
               (SE-051, `tarwin-security/Sources/TarwinSecurity/
               SpeculationAdmission.swift`) still have no caller outside
               `tarwin-security`, and no source of `TarwinKernel` imports
               `TarwinSecurity` although `build-kernel.sh:144` compiles it into
               the image. §25.8 says "The mitigation set per CPU model is a
               table in the kernel, updated with trains": two tables exist and
               the one a train's security module carries is not the one
               consulted.
            2. aarch64 passes `firmware: .notSupported` unconditionally
               (`ArchAarch64.swift:145`), so firmware is never asked: a core
               without FEAT_CSV2_3, FEAT_ECBHB or FEAT_CLRBHB and without a
               table row is refused even where its firmware implements
               `SMCCC_ARCH_WORKAROUND_3` (`Speculation.swift:222-226` of the
               architecture package). Fail-closed, so not a breach of §25.8,
               but the firmware branch of the admission is unreachable from the
               kernel.
            3. Only the boot processor is admitted: the linked kernel starts no
               secondary processor (`tessera/build/tarwin-kernel/README.md:112-115`), so
               "per CPU model" over a heterogeneous machine is unexercised.
            4. rv64 admits nothing: `archInstallTraps` of `ArchRv64.swift:
               99-111` calls no admission, and `rvSpeculationAdmission` and
               `publishRv64EntrySpeculation` (`tarwin-arch-rv64/Sources/
               TarwinArchRv64/Speculation.swift:179`, `:195`) have no caller
               outside their package. The rv64 kernel therefore comes up on
               any core.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "28758-28800")

        DocMarkdown(#"""
        §25.8, stands: "Process to process: indirect-branch prediction
            barrier on context switch between different security domains" is
            still decided only inside the architecture packages
            (`armProcessPredictionBarrierRequired(fromJob:toJob:)`,
            `tarwin-arch-aarch64/.../Speculation.swift:11`; the rv64 and x64
            forms at `Speculation.swift:11` of each; the hosted form at
            `tarwin-arch-hosted/.../Speculation.swift:139`, `:261`). No source
            outside them passes a job: the linked kernel switches with the
            plain `switchArmMachineContext(save:restore:)` and
            `switchRv64MachineContext`, and the launch of `tessera.init` is not
            wired (`tessera/build/tarwin-kernel/README.md:112-115`), so no
            process runs and the row has no subject yet. "core scheduling so SMT siblings only run
            threads of the same security domain" is `SchedulerCoreTopologyBuild`
            in `tarwin-sched/Sources/TarwinSched/CoreTopology.swift`, called by
            no source. "Guest to host" stands as the section 23 entry has it
            (`X64GuestSpeculationControl` named only in `tarwin-arch-x64`).
            "Within kernel: array index masking on user-controlled indices" has
            the users it had (`speculationSafeIndex` in `Keyring.swift`,
            `ProtectedRecordTables.swift`, `ProtectedRecords.swift`), none
            outside `tarwin-security`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "28801-28820")

        DocMarkdown(#"""
        §25.2 and §25.2.1, stands with moved evidence: `KernelProtectedData`
            is constructed only inside `HostedProtectedData` (`tarwin-security/
            hosted/Sources/TarwinSecurityHosted/ProtectedData.swift:86`) and is
            held as a field by `ProcessImageMemoryInstaller` (`tarwin-loader/
            loader-memory/Sources/TarwinLoaderMemory/ProcessImageInstall.swift:
            208`, `:233`; LD-143, the section 7 entry). Neither
            `tessera/build/tarwin-kernel` nor `tessera/build/tarwin-hosted`
            names `KernelProtectedData`, `HostedProtectedData`, `GatedWriter`
            or `HostedCodeSigning`, so "The protected data is: page tables;
            credential, entitlement, and code-signing state; the handle-table
            roots; and the trust store" has no kernel composition behind it.
            `UserCopyGate` is named only by its own file; the protection keys
            are where the fold of 5046 left them (POE still unused,
            `tarwin-security/ports/Sources/TarwinSecurityPorts/Aarch64.swift:
            12`); x64 supervisor shadow stacks are still not activated
            (`tarwin_x64_activate_shadow_stack` only in `tarwin-arch-x64`;
            `tessera/build/tarwin-kernel/README.md:123-124`, `:131-133`).
            "Stack protection | Canaries on functions with stack buffers": 85
            build scripts under `tarwin` and `tessera/build` now pass
            `-disable-stack-protector` (64 at 3633); `build-kernel.sh` is not
            one of them, and `installKernelStackGuard` is named only by
            `tarwin-security/stack-protector/StackProtectorRuntime.swift`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "28821-28842")

        DocMarkdown(#"""
        Corrected: older text of this entry (the fold of LD-127) says the
            hosted kernel "still uses `HostedImageLoader(space:cache:)`". It no
            longer names `HostedImageLoader`. It admits an image with
            `TarwindAppTrust.admit` (`tessera/build/tarwin-hosted/Sources/
            TarwindSigning/Admission.swift`, one pinned hosted debug key) and
            then `HostedVerifiedImage.admit(bytes, requiresEntry: true)`
            (`Sources/TarwindKernel/LaunchImage.swift:120-129`).
            `HostedImageLoader.init(space:cache:codeSigning:)`
            (`tarwin-loader/hosted/TarwinLoaderHosted/Sources/TarwinLoaderHosted/
            Loader.swift:128`) and `HostedCodeSigning` (`CodeSigning.swift:13`)
            are constructed by no source.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "28843-28853")

        DocMarkdown(#"""
        §25.3: rule 1 to 3's decision `signerPermitted`
            (`tarwin-security/Sources/TarwinSecurity/Trust.swift:21`) is called
            by the compile service (`CompileService.swift:64`, `:323`) and now
            by `tarwin-probe/Sources/TarwinProbeSecurity/
            SignatureVerification.swift:77`; the loader keeps its own admission
            (the section 7 entry). Rule 4 has the evidence the section 7 and 9
            entries record (`Revocation.swift`, `RevocationWire.swift`, the
            loader's `RevocationAdmission.swift` and `ImageCatalog.swift`,
            LD-144; the train's `revocations` in `TarwinUpdateAuthority/
            PlatformTrainAuthority.swift:91-245`). The compile-service role is
            still named only inside `tarwin-security`. Unchanged: no kernel
            composition verifies an image against the trust store of §25.3's
            table; the hosted kernel's one debug key is the "Developer |
            Images on devices in developer mode" row at most.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "28854-28867")

        DocMarkdown(#"""
        §25.4, changed in three ways, none of which closes a gap:
            1. The enforcing packages now read the caller's entitlement word
               through a machine boundary instead of a stored constant:
               memory through `MemoryCallMachine.entitlements(of:)`
               (`tarwin-mm/memory-kernel/Sources/TarwinMemoryKernel/
               MemoryCallMachine.swift:15`, `KernelMemoryContext.swift:58-59`;
               the `tessera.driver` checks are at `tarwin-mm/calls/Sources/
               TarwinMMCalls/MemoryCalls.swift:320`, `:1081`; the file
               `tarwin-mm/Sources/TarwinMM/MemoryCalls.swift` cited earlier in
               this entry no longer exists), power through
               `PowerCallMachine.holdsPowerEntitlement` (`tarwin-power/
               power-kernel/Sources/TarwinPowerKernel/KernelPowerSpace.swift:
               29`, `KernelPowerContext.swift:57-64`), timers through
               `TimerCallMachine.wakeEntitled` (`tarwin-ipc/kernel/Sources/
               TarwinIPCKernel/KernelTimerContext.swift:14`, `:114`), `Deadline`
               and the GPU through the object layer's
               `effectiveEntitlements(tree:)` (`tarwin-syscall/providers/
               Sources/TarwinCallKernel/ThreadSpace.swift:378`,
               `ThreadSpawn.swift:113`; `tarwin-gpu/Sources/TarwinGPU/
               Context.swift:191`, `:230`). Every conformer of the three machine
               protocols is a test host (`tarwin-mm/memory-kernel/Tests/
               TarwinMemoryKernelTests/Host.swift:578`, `tarwin-power/
               power-kernel/Tests/TarwinPowerKernelTests/Host.swift:430`,
               `tarwin-ipc/kernel/Tests/TarwinIPCKernelTests/Host.swift:396`).
            2. `launchExecutable` (`tarwin-loader/loader-memory/Sources/
               TarwinLoaderMemory/ImageProcessLaunch.swift:272`) has a caller,
               `ProcessImageMemoryInstaller` (`ProcessImageInstall.swift:385`),
               which records the process's entitlements in protected data
               (`loader-kernel/.../ImageInstance.swift:189`, `:197`). Process
               creation intersects them with the request
               (`tarwin-syscall/providers/Sources/TarwinCallKernel/
               ProcessCreation.swift:192`) through `ProcessLaunchMachine`
               (`:53`), whose conformers are two test hosts
               (`providers/Tests/TarwinCallKernelTests/Host.swift:719`,
               `libtessera/Tests/LibTesseraNativeTests/TaskKernelTests.swift:
               799`). No kernel composition holds the installer.
            3. The hosted kernel takes a child's entitlements from the image's
               signed note, intersected with the parent's
               (`tessera/build/tarwin-hosted/Sources/TarwindKernel/
               LaunchExecution.swift:218-220`), by name, without
               `kernelEntitlementTranslation`.
            The eight decisions of `tarwin-security` (`deadlineSchedulingPermitted`,
            `virtualMachineCreationPermitted`,
            `extendedMemoryFootprintLimitPermitted`,
            `driverMemoryOperationPermitted`, `wakeSourcePermitted`,
            `systemWakeLockPermitted`, `networkEndpointCreationPermitted`,
            `emberEntitlementGranted`) are still named only by their defining
            files; the enforcing packages test the bit themselves. Gaps (1) to
            (3) of the entry read at 2494 stand.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "28868-28916")

        DocMarkdown(#"""
        §25.4, new findings in the hosted kernel (the one composition where
            a process holds entitlements at all):
            1. `tessera.driver` grants every entitlement bit to the memory
               calls: `guard let entitlements = process.launchEntitlements else
               { return .max }; return entitlements.contains("tessera.driver")
               ? .max : 0` (`Sources/TarwindKernel/MemoryObjects.swift:154-155`).
               §25.4 gives `tessera.driver` "Physical-range objects, DMA,
               interrupts (drivers)" and `tessera.memory.extended-limit` its
               own row ("A higher memory footprint limit"); a driver image
               there also passes any check on the extended-limit bit, and an
               image holding only `tessera.memory.extended-limit` gets no bit
               at all.
            2. The network entitlements do not come from the image:
               `process.networkEntitlements` (`EndpointRegistration.swift:
               16-21`) is set through a grant (`Grants.swift:63`), although
               §25.4's first sentence says "Entitlements are named authority
               recorded in the signed entitlement note (section 7.1)" and the
               same kernel reads the note for the launch.
            3. `tessera.power.wake` is a flag (`Storage.swift:60`,
               `TimerIntegration.swift:71`) that only a test sets
               (`Tests/TarwindKernelTests/TimerTests.swift:149`), so no hosted
               process can arm a wake timer.
            4. A kernel-created process (`launchEntitlements == nil`,
               `Storage.swift:43`) is unrestricted, which is the bootstrap
               process and conforms; `tessera.process.launch`
               (`LaunchExecution.swift:126-127`) is LibTessera's, not a row of
               §25.4, and §25.4's last sentence ("LibTessera's services check
               further entitlements of their own") covers it since the hosted
               kernel plays the launcher.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "28917-28945")

        DocMarkdown(#"""
        §25.4, `tessera.hypervisor`: `admitGuest` takes the answer as two
            flags (`tarwin-hv/Sources/TarwinHV/Guest.swift:80-102`,
            `hasEntitlement`, `hasResource`) and no source computes either from
            a process; with no `Hypervisor` resource created at boot (the
            section 9 entry) both are unreachable.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "28946-28950")

        DocMarkdown(#"""
        §25.5 to §25.7, stands: the bootloader sets the boot information's
            security byte (debug image, developer mode, standard installation:
            `tarboot/.../KernelPlacement.swift:169`,
            `SoCKernelBootPreparation.swift:348`, `UEFIKernelBoot.swift:451`)
            and `tarwin-boot/Sources/TarwinBoot/BootInfo.swift:105` validates
            it, but no composition under `tessera/build` reads it, so §25.5's
            "standard installation" and §25.3's developer-mode rule are decided
            by nothing that runs. `TarwinSecurityService` has no importer
            outside its package. `KernelKeyring` (`Keyring.swift:62`) now has
            users that take it as a parameter (`VolumeKeys.swift:192`,
            `DeviceSignature.swift:15`, `trfs/Sources/TRFSKeys/VolumeKey.swift:
            39`, `:62`: §25.7's "the file-system keys TRFS derives") and is
            still constructed by no source; the call table has no call for
            keys, attestation or sealing and the object layer no key kind (open
            question 25 stands).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "28951-28965")

        DocMarkdown(#"""
        §25.1 and §25.9: no user or group identity and no superuser is
            named in `tarwin-object`, `tarwin-task` or `tarwin-syscall`, as
            §25.1 rule 1 requires; §25.9's sandbox is the resource set, whose
            state the section 9 entry of 10344 holds.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "28966-28969")

        DocMarkdown(#"""
        Run for this entry (`nice -n 10 swift test -j 2 --filter
            'EntitlementParityTests|EntitlementOperation|SpeculationAdmission|
            Trust'` in `tarwin-security`): the five tests the filter selects
            pass, among them the parity of the signed names with the object
            layer's bits. Not run: the kernel image and its boot check (QEMU
            here is 6.2, and the x64 admission needs a host processor), the
            hosted kernel's suites.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "28970-28976")

        DocMarkdown(#"""
        Folded at 11421 (SE-063, the change of 11393; read, tests not run),
          §25.2/§25.2.1's aarch64 protected-data mechanism. `Aarch64PermissionOverlay`
          (`tarwin-security/ports/Sources/TarwinSecurityPorts/Aarch64.swift:71`) is
          the FEAT_S1POE gate: assembly reads and writes `POR_EL2`, a gate uses a
          nonzero overlay index, `leafWithOverlayIndex` marks the leaf read-write
          and never executable, `install` sets TCR2_EL2.POE on the calling CPU,
          reads it back and closes the index, and open/close change only that
          index's four-bit field. **Gaps, stated by SE-063 and confirmed by grep:**
          the aarch64 feature decoder does not yet report S1POE and no kernel image
          installs the overlay or marks protected-data leaves with it; the evidence
          is host tests and the Embedded Swift compile, not a target. Status
          unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "28978-28989")

        DocMarkdown(#"""
        Folded at 12129 (FZ-033 and the rv64 probe, the changes of 12043 and
          12020; read, neither run), §25.8. The hardening fuzz target now
          compares the train-versioned CPU mitigation table with an independent
          restatement of architecture-specific row matching, wildcards, ranges,
          exact pins, first-match precedence, train equality, row storage and
          the 64-row capacity (`conformance/fuzz/Sources/HardeningFuzz/HardeningFuzz.swift`,
          the mitigation-table oracle at `:997` to `:1138`; decision FZ-033).
          The rv64 speculation-entry probe executes the package's real `Entry.S`
          from user mode under no overwrite, two branch-history depths, two
          return-stack depths and the combined form, using retired-instruction
          deltas under `-icount` to prove each control word's exact iteration
          count (`tarwin-arch-rv64/tests/SpeculationEntryProbe/run.sh` and
          `Boot.S`); it is registered as `probe.rv64.speculation-entry`
          (`conformance/Sources/HostSuites/Registry.swift:1280`). **Gaps:** the
          fuzz target and probe were not run here, QEMU on this machine is too
          old for the probe's stated requirement, and the kernel still needs a
          composition that admits and publishes these mitigation words on every
          hart. AA-071's MTE probe improvement of 12071 is likewise target
          evidence not run here: it executes LDG/STG, bulk tag erasure and the
          packed 512-byte tag-image round trip through real tagged-memory
          translations, but changes no kernel composition.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "28991-29011")

        DocMarkdown(#"""
        Folded at 12537 (the change of 12468; `PageTableEntryValidationTests`
          run here, 10 passed), §25.2.1's fail-closed validation of protected
          page-table writes. The aarch64 decoder of
          `tarwin-security/Sources/TarwinSecurity/PageTableEntryValidation.swift`
          now rejects bit 16 of a level-2 block descriptor together with the
          reserved low output-address bits (`:84` to `:93`): the bit can be
          FEAT_BBM's translation hint on hardware that has the extension, but the
          decoder is given no feature evidence and the kernel never produces it.
          The filtered test passed, including
          `testReservedAndUnproducedEncodingsAreRefused`, and its benchmark sample
          did not grow from 10k to 1M entries on this shared host. **Gaps:**
          this narrows one validator input only; the gated writer itself, the
          protected-data composition and the target evidence gaps of the section
          stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "29013-29026")

        DocMarkdown(#"""
        Folded at 12750 (SE-065, the change of 12736; `KernelProtectedPageTableTests`
          run here, 6 passed), §25.2 and §25.2.1. `KernelProtectedData` now has a
          caller-chosen whole-page translation-table region after its fixed
          protected records; `writeProtectedPageTableEntry` opens exactly the
          containing page's per-CPU alias or key, decodes the hardware entry,
          asks the memory manager's physical-role lookup and stores only a valid
          word, and `readPageTableEntry` is the matching read
          (`tarwin-security/security-kernel/Sources/TarwinSecurityKernel/ProtectedData.swift:330`
          to `:367`). The tests cover valid/refused stores, independent CPUs,
          nested-write refusal, alias-close failure, layout and a regionless
          protected object. **Gaps:** a search outside tests finds no caller of
          either function, so no memory manager writes page tables through the
          gate and no target or kernel composition evidence exists. The earlier
          protected-data composition gaps stand; the status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "29028-29041")

        DocMarkdown(#"""
        Folded at 13079 (FZ-038, the change of 13078; read, not run), §25.3
          rule 2's requirement that a sealed code page verify against the build
          identifier at page-in. The sealed-code half of `ImagePagingFuzz`
          (`conformance/fuzz/Sources/ImageFuzz/ImagePagingFuzz.swift`, especially
          the `sealedCodePageIn` driver around `:500`) plays correct, reordered,
          incomplete, corrupted and forged page proofs into sealed compile-service
          objects, including out-of-range pages and attempts after invalidation.
          The independent oracle knows the valid geometry and next-chunk state;
          defects that cannot alter the proof actually offered are sound rather
          than falsely negative. **Gaps:** this is registered fuzz evidence only;
          it was not run here, it exercises package state machines rather than a
          target kernel, and it does not close the signed-code composition gaps.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "29043-29054")

        DocMarkdown(#"""
        Folded at 13243 (SE-066, the change of 13243; read, tests not run),
          §9.4's boot resources and §25.2's protected data. Resource creation now
          distinguishes `created`, invalid input, sealed, duplicate kind/object,
          corrupt directory and the exact gate-store failure
          (`tarwin-security/Sources/TarwinSecurity/ProtectedRecordTables.swift:375`
          to `:494`); `KernelProtectedData.createResourceDetailed` performs that
          detailed decision under the same protected-data store lock whose ordering
          the validating write re-checks inside the gate
          (`security-kernel/Sources/TarwinSecurityKernel/ProtectedData.swift:397`
          to `:404`). `resourceObject` resolves a kind fail-closed to zero for an
          empty or corrupt record (`:406` to `:410`). The duplicate scan is over
          the fixed kind directory, not a scan that grows with unrelated kernel
          state. **Gap:** searched at 13327, only tests call either API; no boot
          composition creates resources through it and no consumer resolves a
          resource object before handles exist. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "29056-29070")

        DocMarkdown(#"""
        Folded at 15123 (SE-068, the change of 14773; read, tests not run),
          §25.2/§25.2.1 protected translation tables.
          `KernelProtectedData.clearProtectedPageTablePage` zeros one
          region-local table page through one masked per-CPU writable-alias open
          (`tarwin-security/security-kernel/Sources/TarwinSecurityKernel/ProtectedData.swift:385`
          to `:428`). The operation is confined to the named protected page,
          refuses invalid indexes and keeps an alias-close failure fatal; zero
          needs no target-role lookup because it is the non-present encoding on
          every architecture. The test fills words in two pages, clears only the
          first and proves the second unchanged
          (`ProtectedPageTableTests.swift:176` to `:205`), and the benchmark is
          the required scale evidence. **Gap:** at 15074 the only callers found
          are tests and the benchmark; no memory-manager production path or
          kernel composition uses the gate to initialize a table page. The
          protected-data composition gap stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "29072-29086")

        DocMarkdown(#"""
        Folded at 15123 (LD-155, the change of 14681; read, tests not run),
          §25.3, §25.5 and §25.6's shared boot facts. Appendix A.1's security
          byte now has one canonical decoder, `TarwinSecurity.BootSecurityState`
          (`tarwin-security/Sources/TarwinSecurity/BootSecurityState.swift:1` to
          `:49`): bits 0 to 4 are Secure Boot, debug image, developer mode,
          standard installation and soft reboot, and reserved bits 5 to 7 refuse
          the state. The loader's names are aliases of it, `LoaderSignerContext`
          and `KernelImageTrust` take the whole measured state rather than
          separately read booleans (`tarwin-loader/Sources/TarwinLoader/SignerAdmission.swift:60`
          to `:70`; `KernelImageTrust.swift:219` to `:241`), and attestation's
          `InstallationMode` takes exactly installation kind, developer mode and
          debug image from the same value
          (`tarwin-security/Sources/TarwinSecurityService/Attestation.swift:46`
          to `:57`). Tests cover independent bits, reserved-bit refusal, signer
          admission and the attestation mode. **Gaps:** this removes a decoder
          divergence hazard; it does not prove that a production kernel writes,
          reads or attests the byte in a linked boot, and the signer/attestation
          composition gaps stand. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "29087-29104")

    }
}
