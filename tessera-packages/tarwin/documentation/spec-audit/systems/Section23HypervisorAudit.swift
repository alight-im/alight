import DocKit

/// Specification audit for §23, The hypervisor. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 26799–27341.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§23 The hypervisor — Partial", path: "tarwin/spec-audit/systems/23-the-hypervisor")
enum Section23HypervisorAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 26799–27341. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "26799-27341")
            .docAttribute("audit-source-sha256", "4f34f822766d5b2d8864aa07b3aac6a3e031f5c9aaf6aec22279a3732997854e")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16161 (the change of 16142; read, not run), §23.6. Nested entry
          reflection semantics are corrected at the instruction boundary: a reflected
          inner exit completes the guest hypervisor's `enterGuest`, an outer-consumed
          exit does not, and outer machine work is not counted as outer guest
          instructions. This makes the HV-034 register-page contract match the
          trap-and-redirect semantics it already claimed. Host execution of the exact
          TVISA engine only; no hardware nested virtualization port ran. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "26801-26808")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15824, HV-034; read, not run), §23.6.
          `tarwin-hv/nested` now implements one architecture-neutral
          trap-and-redirect nested-virtualization contract. A guest hypervisor's
          inner vCPU is a validated 4/16 KiB little-endian register page;
          malformed control never forms a partial inner CPU, system registers
          `0x8000_0000 + n` are exactly words of that page, `enterGuest` exits
          at its own instruction, and the kernel runs the inner TVISA vCPU
          through direct or stage-one translation before writing state and exit
          record back together. Outer interception always wins; cancellation,
          host interrupts and budget are outer run-control events and are never
          reflected, while a reflected exit skips the completed `enterGuest`.
          TVISA execution itself is exact two-word little-endian instructions
          over 31 registers, including memory, port, system-register, interrupt,
          counter, attestation and guest-entry forms. This narrows the §23.6
          gap to composition and hardware acceleration: no host CPU port or
          booted hypervisor yet runs this engine through FEAT_NV2, VMCS
          shadowing, nested SVM or nested H. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "26810-26826")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15640; read, not run), §23.
          `tarwin-hv` now rejects malformed AArch64 trap syndromes in the
          hypercall and system-exit paths rather than decoding them into
          behavior (`tarwin-hv/Sources/TarwinHV/Hypercall.swift`,
          `SystemExit.swift`), with the fuzz corpus recording the defect class
          (`conformance/fuzz/README.md`). Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "26828-26833")

        DocMarkdown(#"""
        Folded at 13729 (the change of 13717, HV-033; `SVMExitFuzzTests` run
          here, 2 passed): vCPU register-set calls now
          ask the backing whether the architecture and wired slots offer the set
          before validating or pinning the caller's buffer, so unsupported-feature
          refusal is object-determined and the order is handle errors, set
          availability, then buffer shape. The fixed exit record also zeroes the
          target-register word for every reason other than MMIO or system-register
          access; consequently the earlier open `svm-exit` defect
          `exception-target-register-nonzero` no longer appears in the fuzz ledger.
          The `system-exit` defect `arm-malformed-esr-accepted` remains open. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "26835-26845")

        DocMarkdown(#"""
        Folded at 13693 (the change of 13686, FZ-040; read, not run): the
          `system-exit` fuzz target mutates aarch64 ESR syndromes and rv64
          virtual-instruction trap state against an independent decode oracle,
          including HVC immediates and RES0 bits, WFI/WFE interrupt shapes, MSR/MRS
          selectors, delegation callback order, transformed instructions and CSR
          forms. Its first landing exposed the open defect
          `arm-malformed-esr-accepted`: malformed upper/RES0 syndrome bits can still
          be accepted as WFI or MSR/MRS authority, and the HVC mask omits bit 24
          (`conformance/fuzz/README.md:90`). This is negative conformance evidence,
          not a passed row. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "26847-26856")

        DocMarkdown(#"""
        Folded at 13568 (the change of 13401, FZ-039; read, not run): the
          `svm-exit` fuzz target mutates raw AMD #VMEXIT codes, information words,
          registers, MSR policy, decode-assist bytes and VMRUN quarantine state
          against an independent architectural oracle. Its first landing exposed and
          the fuzz README still records the open defect
          `exception-target-register-nonzero`: `svmExit` puts an exception's
          EXITINFO1 error word in the fixed exit record's target-register field,
          although §23.3/HV-015 give that field meaning only for MMIO and
          system-register exits (`tarwin-hv/Sources/TarwinHV/SVMHost.swift`). This
          is a failing-closed gap in implementation evidence, not a waiver. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "26858-26868")

        DocMarkdown(#"""
        §23.1: creation is refused without the entitlement or the resource
          (`tarwin-hv/Sources/TarwinHV/Guest.swift:78`, `admitGuest`); the
          entitlement is read from the signed set at
          `tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift:349`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "26870-26873")

        DocMarkdown(#"""
        §23.3 `dirtyLog`: bitmap `DirtyLog.swift`, ring `DirtyRing.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "26874-26874")

        DocMarkdown(#"""
        §23.6, read at 2456 ("on hardware with FEAT_NV2, VMCS shadowing or
          nested SVM, or the RISC-V nested H facilities, `configuration.nested`
          exposes virtualization to the guest; elsewhere it is unavailable";
          "Arm CCA realms, AMD SEV-SNP and Intel TDX, behind
          `configuration.confidential`"): **Gap.** Only the admission exists:
          `admitGuest` refuses `nested` or `confidential` when the host's
          `GuestCapabilities` (`Guest.swift:50`) lacks them, and requires
          attestation and separate support for the combination (HV-002). The
          aarch64 package detects FEAT_NV2 and FEAT_RME
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ProcessorFeatures.swift:131`);
          x64 and rv64 detect neither nested nor confidential support. No source
          in `tarwin-hv` or the architecture packages implements either mode (no
          NV2 guest state, VMCS shadowing, realm, SEV-SNP or TDX), and nothing
          turns detected features into `GuestCapabilities`: its one construction outside
          tests is the conformance guest's limit case, with both false
          (`conformance/guest/Sources/GuestCases/Limits.swift:393`). Both modes
          are optional, so reporting them unavailable conforms; a kernel
          composition has to build the capabilities from the CPU for that to be
          what happens.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "26875-26893")

        DocMarkdown(#"""
        §23.3: calls `tarwin-hv/Sources/TarwinHVCalls/MachineCalls.swift:53`; all
          ten exit kinds `tarwin-hv/Sources/TarwinHV/Guest.swift:150`.
          A vCPU stopped at a wait exit is re-entered only when its controller has
          an interrupt; `run` sleeps meanwhile (`Guest.swift`
          `begin(_:interruptPending:)`, `Native.swift` `runIdleAwareCpu`, HV-023).
          No architecture run path calls it yet: the probes still use `runCpu`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "26894-26899")

        DocMarkdown(#"""
        §23.4: posted interrupts `X64Interrupts.swift:1`; Intel VMX
          `VMXControls.swift:18`. §23.5: `Assignment.swift:16`.
          Nested page tables for NPT `GuestRadixTables.swift:4`.
          SVM host mode: VMCB layout, admission, control area, ASID pool, exit
          classification, AVIC table entries and exits `SVMHost.swift:1`; TSC offset
          and scaling in both hardware encodings `SVMHost.swift` (`X64TscScaling`).
          The x64 QEMU stage-two probe classifies its real VMMCALL and nested-fault
          exits through `svmExit`.
          §23.4 paravirtual clock and §23.7 guest side (hypervisor detection, clock
          and steal-time readers, kick/yield hints, spin policy), with the
          kernel-handled hypercall and MSR decode for all three architectures
          `Paravirtual.swift:1`.
          The x64 guest entry and exit, for SVM and for VMX, with the §25.8
          guest-to-host mitigations: `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S`
          (`tarwin_x64_svm_run`, `tarwin_x64_vmx_run`; AX-045), executed by
          `tarwin-arch-x64/tests/GuestEntryProbe/run.sh` (SVM on QEMU, VMX through
          KVM on an Intel host). The rv64 guest entry and exit:
          `tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S`
          (`tarwin_rv64_guest_run`; AR-049), executed by
          `tarwin-arch-rv64/tests/GuestEntryProbe/run.sh`.
          §23.4 "local APICs" as the guest sees them: xAPIC page and x2APIC MSRs,
          interrupt-command routing across vCPUs and INIT/startup bring-up,
          `X64ApicRegisters.swift` (`X64LocalApicRegisters`, `X64ApicBus`; HV-024).
          The Intel run path composing these (control-register, CPUID, MSR, port,
          halt, hypercall and stage-two exits, interrupt and NMI injection, the APIC
          timer by preemption timer): `VMXGuestCpu.swift`, `X64GuestCpuid.swift`,
          `X64GuestWalk.swift` (HV-025), proven by replayed exits in
          `tests/TarwinHVTests/VMXGuestCpuTests.swift`.
          To verify: `VMXGuestCpu` on a VMX processor with a real guest; nothing has
          executed it outside host tests.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "26900-26929")

        DocMarkdown(#"""
        **Gaps:** nothing in `tarwin-hv` calls the x64 or rv64 guest-entry routines
          yet (its stage-two probes still carry their own entry stubs); aarch64 has
          no guest-entry routine in its architecture package; GICv4.1 direct injection
          (`GICv4.swift:1`: capability gate, vPE identifiers, VMAPP/VMAPTI/VMOVI/VMOVP
          encodings, vPE residency and doorbell) is not yet driven by a physical ITS
          command queue (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/GICv3ITS.swift:29`
          owns that queue) and QEMU 6.2 models no GICv4, so it has host tests only;
          the paravirtual records are computed and decoded, and the scheduler's
          events now carry the three transitions `StealTimeAccount` takes (decision
          TS-105), but no kernel composition forwards them to it yet;
          §23.8 targets are unmeasured.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "26930-26940")

        DocMarkdown(#"""
        At 2620 (HV-026, VM-043, landed at 2605), §23.2 and §23.3 on x64:
          `VMXGuestCpu` has now run on a VMX processor. `tarwin-hv/tests/VMXMachine`
          is a bare-metal Embedded Swift image that is the whole kernel of one
          QEMU/KVM machine with nested VMX and runs the package's stage-two
          tables, run admission, run path and local APICs unchanged; tvmm boots
          Linux on it with one and four processors
          (`tvmm/tests/TVMMTests/VmxMonitorGate.swift:22`). This settles the "to verify" above
          (`VMXGuestCpu` on a VMX processor with a real guest). It is a test composition, as its
          README says: one host processor, no object layer (handles are small
          integers, a memory object is a range of RAM), the §23.3 calls carried
          through a mailbox rather than the system-call path, and nested
          virtualization only. Not run for this audit (it needs a host whose
          KVM offers nested VMX). At 2604 `TarwinHV` did not compile in the kernel
          profile (`X64ApicBus.swift:52`, `:136`; Overall 1); HV-027, landed at
          2630, states that the APIC bus now allocates nothing and the module
          compiles there. Not rebuilt here since; the composition's README
          still lists it as not compiling
          (`tessera/build/tarwin-kernel/README.md:59`), and no linked kernel
          calls the hypervisor. SVM, aarch64 and rv64 have no such run.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "26941-26959")

        DocMarkdown(#"""
        HV-028, §23.3 `getRegisters`/`setRegisters` on x64: sets 4 (extended
          processor state), 5 (the in-kernel local APIC) and 6 (the XSAVE image)
          complete the context of a stopped vCPU, so that §24.4 snapshots and
          migration have something to carry. Layout and validation
          `tarwin-hv/Sources/TarwinHV/X64ContextState.swift`; APIC capture and
          restore `X64ApicRegisters.swift` (`capture`, `restore`); the Intel run
          path's side `VMXGuestCpu.swift` (`captureExtended`, `loadExtended`);
          call routing `tarwin-hv/Sources/TarwinHVCalls/IntegerCalls.swift`
          (`transferContextState`). Proven by host tests only
          (`tests/TarwinHVCallTests/IntegerCallTests.swift`,
          `tests/TarwinHVTests/VMXGuestCpuTests.swift`). **Gaps:** the VMX machine
          monitor does not carry these sets (its mailbox payload is 64 words), so
          no real processor has had a context restored through this code; no
          kernel composition implements the hook; aarch64 and rv64 have no
          equivalent sets (system registers, GIC/AIA state, vector state), and SVM
          has no run path to capture from.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "26960-26975")

        DocMarkdown(#"""
        Read at 2973, clause by clause, caller by caller. The kernel profile
          first: `tarwin-hv/check-profile.sh` was run here at 2916 (before HV-028
          landed) and passes on
          `aarch64-none-none-elf`, `x86_64-unknown-none-elf` and
          `riscv64-none-none-eabi` (`TarwinHV` and `TarwinHVCalls`, `-O
          -no-allocations`, Embedded Swift), so HV-027's statement holds and
          `tessera/build/tarwin-kernel/README.md:59`, which still lists
          `TarwinHV` as not compiling there, is out of date. The rest of the
          read found the following, each a **Gap** unless said otherwise.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "26976-26984")

        DocMarkdown(#"""
        §23.3, the calls. `VirtualMachineCalls`
            (`tarwin-hv/Sources/TarwinHVCalls/MachineCalls.swift:113`) and
            `IntegerRegisterCalls` (`IntegerCalls.swift:74`) decode the eleven
            numbered calls (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:151`
            to `:161`) over the protocols `VirtualMachineCallContext`
            (`MachineCalls.swift:29`) and `RegisterCallContext`
            (`IntegerCalls.swift:8`). Nothing in a kernel implements either
            protocol: the implementers are the fuzzer's `MachineRecorder`
            (`conformance/fuzz/Sources/HypervisorFuzz/MachineContext.swift:23`),
            the package's test fixtures and the hosted port test's `HostedContext`
            (`tarwin-hv/tests/TarwinHVPortTests/HostedKernel.swift:174`). Neither
            the linked kernel (`tessera/build/tarwin-kernel`) nor the hosted one
            composes them, so every hypervisor call from a process is refused as
            unknown.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "26985-26998")

        DocMarkdown(#"""
        §23.1 ("Creating virtual machines requires the entitlement
            `tessera.hypervisor` (VMMs, the Android subsystem, developer tools)
            or the `Hypervisor` resource."):
            the decision `virtualMachineCreationPermitted`
            (`tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift:21`)
            has no caller in any source; `admitGuest` (`Guest.swift:78`) takes the
            answer as booleans that only tests and the conformance guest
            (`conformance/guest/Sources/GuestCases/Limits.swift:424`) supply.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "26999-27006")

        DocMarkdown(#"""
        §23.1 ("Tarwin runs at EL2 with VHE on aarch64, in VMX root or SVM
            host mode on x64, and in HS-mode on rv64."): on aarch64 the linked
            kernel does enter the VHE host regime and checks the read-back
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:94`
            to `:129`) - conformant for that sentence. On x64 nothing outside
            tests and the `VMXMachine` test image executes VMXON or sets
            `EFER.SVME` and `VM_HSAVE_PA`, which
            `tarwin-arch-x64/Sources/TarwinArchX64/GuestEntry.swift:102` states as
            its caller's duty. On rv64 nothing outside tests writes `hgatp`,
            `hedeleg` or `hideleg` (`tarwin-arch-rv64/Sources/TarwinArchRv64/GuestEntry.swift:33`
            leaves `hgatp` to its caller).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "27007-27017")

        DocMarkdown(#"""
        §23.2 ("One guest CPU, run by the thread that created it"):
            `VirtualCpuState` refuses another thread (`Guest.swift:176`, `:206`) -
            mechanism. `admitVcpu` (`Guest.swift`) bounds a machine at §32's 512
            virtual CPUs and by nothing else (HV-029): it no longer refuses a
            machine with as many virtual CPUs as the host has processors, a bound
            neither §23 nor §32 states and that refused the processor overcommit
            §23.8's density target presumes. §24.2's "Up to the host's count" is
            tvmm's, not the kernel's.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "27018-27025")

        DocMarkdown(#"""
        §23.3, the exits ("`Exit` reports one of: MMIO access … and canceled
            run."): `GuestExit` (`Guest.swift:149`) names the ten kinds and the
            exit record carries them (`ExitWire.swift`, twelve words). `.reset`
            is produced by nothing. `.shutdown` is produced on x64 only
            (`SVMHost.swift:454`, `VMXGuestCpu.swift:1006`): `armSystemExit` and
            `rvSystemExit` (`SystemExit.swift:4`, `:28`), which classify PSCI and
            SBI system-reset requests, have no caller outside tests. `.debug` is
            produced on SVM only (`SVMHost.swift:493`). "guest exception the VMM
            asked to see": no call lets a monitor ask (§23.3 lists none, see open
            question 22); VMX writes an empty exception bitmap
            (`VMXGuestCpu.swift:443`), SVM takes one as a parameter that only
            tests set (`SVMHost.swift:182`), aarch64 and rv64 classify no guest
            exception. `svmExit` (`SVMHost.swift:423`), `runIdleAwareCpu`
            (`Native.swift:58`), `changeMapping` (`Native.swift:97`) and
            `admitAssignment` (`Guest.swift:105`) have no caller outside the
            package and its tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "27026-27041")

        DocMarkdown(#"""
        §23.3 ("VirtualMachine.dirtyLog(range) -> bitmap, or a dirty ring"):
            the call returns the bitmap only, at most 64 words a call
            (`MachineCalls.swift:92`, `:222`). The ring of decision HV-011
            (`DirtyRing.swift`) is reached by no call and by no run path.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "27042-27045")

        DocMarkdown(#"""
        §23.3 ("VirtualCpu.getRegisters(set), setRegisters(set, values)"):
            on x64 the sets are now the complete context of a stopped virtual CPU
            (HV-028, landed at 2933, entry above; `IntegerCalls.swift:127` to
            `:137`). On aarch64 and rv64 they remain integer, program and
            completion (`ProgramState.swift:15`): no floating-point or vector
            state, no EL1 system registers or VS-mode CSRs, no state of the vGIC,
            the AIA files or the virtual timers (§23.4), so a monitor there cannot
            read what §24.4 ("Snapshots of complete machine state to TRFS
            (incremental, using TRFS clones), restore, live migration between
            hosts") has to save. Open question 22.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "27046-27055")

        DocMarkdown(#"""
        §23.4 ("local APIC with APICv or AVIC posted interrupts", "TSC offset
            and scaling"): the VMX run path writes the TSC offset
            (`VMXGuestCpu.swift:441`) and neither TSC scaling nor APICv or posted
            interrupts; `X64TscScaling` (`SVMHost.swift:262`) is used inside that
            file only. The vGIC with ITS, the AIA guest interrupt file
            (`GuestInterruptFile.swift`), the virtual timers and `GuestClock`
            have no caller outside the package and its tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "27056-27062")

        DocMarkdown(#"""
        §23.5 ("VirtualMachine.assignDevice(slot) // with the Hypervisor
            resource or a DeviceKit grant"): `Assignment.swift:14` orders the
            steps over five closures (reserve the stopped device, install nested
            translation, route posted interrupts, map isolated, enable); nothing
            in `tarwin-device` or an architecture package supplies them.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "27063-27067")

        DocMarkdown(#"""
        §23.7 ("Tarwin detects hypervisors and uses paravirtual devices
            (virtio and the paravirtual GPU), the paravirtual clock, steal-time
            accounting and paravirtual spin and yield hints."): the guest side is
            `Paravirtual.swift` (`HypervisorPresence` `:462`, `ParavirtualClock`
            `:24`, `StealTimeClock` `:244`, `ParavirtualKick` `:264`,
            `paravirtualSpinStep` `:540`). No source of `tarwin-time`,
            `tarwin-sync`, `tarwin-sched`, an architecture package or the kernel
            composition names any of them: a Tarwin guest reads no paravirtual
            clock, accounts no steal time and gives no spin hint. The code also
            sits in `tarwin-hv`, above the time, lock and scheduler packages that
            would call it, so they cannot depend on it where it is.
            At 5636 (AH-053, the change of 5622; read, tests not run) the hosted
            machine can be a guest:
            `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/GuestPlatform.swift`
            has `installHypervisor` (`:118`), a hypervisor's side that takes a
            CPU away and gives it back at a delivery point (`hypervisorPreempt`
            `:148`, `hypervisorSchedule` `:166`), stolen time per CPU
            (`hypervisorStolenTicks`, `:217`) and a whole-machine pause
            (`pauseGuest`, `:236`), so code that consumes steal time or a kick
            can be tested on the host. It is a model for such tests: no source
            outside `tarwin-arch-hosted` names any of it, and the gap above
            stands (no scheduler, lock, clock or watchdog code of Tarwin
            consumes a paravirtual record on the host or on a target).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "27068-27090")

        DocMarkdown(#"""
        §33 rule 5 ("The hypervisor API is a LibTessera domain and follows
            LibTessera's versioning."): `tarwin-update/Sources/TarwinUpdate/Versioning.swift:316`
            and `:325` hold the version comparison; `tessera/roadmap/16-libtessera.md`
            has no hypervisor domain. `libtessera/Sources/LibTesseraNative/Hypervisor.swift`
            now has the domain (one typed method per §23.3 operation, typed exits,
            chunked dirty log; LT-025 to LT-028), run against `TarwinHVCalls` in
            `libtessera/Tests/LibTesseraNativeTests/HypervisorKernelTests.swift`.
            **Gap:** tvmm still reaches the calls through its own
            `NativeHypervisor`, not through the domain, and the points of open
            question 22 (guest exceptions, dirty ring, further register sets)
            have no call for the domain to offer.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "27091-27101")

        DocMarkdown(#"""
        §23.4 with §5.1 and §18.2 at 4354 (AH-047, folded at 4400; read,
          tests not run). The hosted virtualization hardware can inject
          directly: a `HostedVirtualizationUnit` made with `hasDirectInjection`
          gives a guest CPU a `HostedGuestInterruptFile`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/DirectInjection.swift:19`,
          `makeInterruptFile` `:224`) of up to 1,023 interrupts, which the guest
          takes after its list registers without an exit; a post to a file that
          is not resident raises its doorbell line; and a message vector can be
          remapped to a file (`routeMessageVector(slot:_:toGuest:interrupt:)`,
          `:258`), so an assigned device's interrupt reaches the guest without
          interrupting a CPU. **Gap that remains:** no source outside
          `tarwin-arch-hosted` and its tests names the file, the doorbell or the
          remapping (searched in every package and `tessera/build`). The posted
          interrupt, AVIC, GICv4.1 and AIA code of `tarwin-hv` and the "route
          posted interrupts" step of `Assignment.swift` are still not run
          against it, and the gaps of §23.4 and §23.5 above stand as written.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "27103-27118")

        DocMarkdown(#"""
        Folded at 5259 (the change of 5206; read, tests not run; it records
          no decision). The hosted machine now models §23.5's translation:
          `assign(device:to:)`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/DeviceAssignment.swift:247`)
          gives a device to a `HostedGuestSpace`, whose stage two then
          translates the device's DMA with the guest's access and feeds the
          dirty log; `bindGuestStage` (`:312`) adds the guest's own tables as a
          first stage walked through stage two; a device is attached to a
          domain or assigned, never both; `invalidateGuestStage` (`:349`,
          `:361`) and `invalidateStageTwo` (`:377`, `:391`) drop cached nested
          translations and `staleAssignedTranslationCount` (`:401`) counts
          those left. **Gap:** nothing of the hypervisor uses it. `assign(device:to:)`,
          `bindGuestStage` and the invalidations are named by no source outside
          `tarwin-arch-hosted` and its `DeviceAssignmentTests`: `tarwin-hv`'s
          hosted port answers the call by appending the slot's name to a list
          (`tests/TarwinHVPortTests/HostedKernel.swift:281`), and the "install
          nested translation" closure of `Assignment.swift` is still supplied
          by nothing, so what the entries above record of §23.5 stands, with
          the model that closure would drive now present.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "27120-27138")

        DocMarkdown(#"""
        Folded at 6370 (AH-055 and AH-056, the change of 6289; read,
          `ConfidentialGuestTests` and `NestedVirtualizationTests` run: 14
          passed), §23.6. The hosted machine now models both optional
          features. Confidential guests: `HostedConfidentialGuest`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ConfidentialGuests.swift:56`)
          with `populate` (`:132`), `reclaim` (`:165`), `makeCPU(entry:)`
          (`:183`), `activate` (`:198`), the unit's `makeConfidentialGuest`
          (`:316`) and `verifyAttestationReport` (`:326`) over a 104-byte
          `HostedAttestationReport` (`:28`). Nested virtualization, on the
          model of FEAT_NV2: `setNestedVirtualization(_:registerPage:)`
          (`Virtualization.swift:707`) redirects the guest's hypervisor
          registers to a page and its guest entry leaves with
          `HostedGuestExit.nestedEntry` (`:366`). **Gap that stands:** no
          source outside `tarwin-arch-hosted` and its tests names
          `makeConfidentialGuest`, `setNestedVirtualization`, `nestedEntry` or
          `HostedConfidentialGuest`. `tarwin-hv` still has only the admission
          of `configuration.nested` and `configuration.confidential`
          (`tarwin-hv/Sources/TarwinHV/Guest.swift:79`–`:102`): it creates no
          realm, shadows no control structure, and has no call by which a
          guest obtains an attestation report (§23.6 rule 2, "with attestation
          reports available to the guest"). The entry above stands, with a
          machine the missing code could be tested on.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "27139-27160")

        DocMarkdown(#"""
        Re-read at 6700, clause by clause, caller by caller (last re-read at
          2973; `vmxRunPathExitBenchmark` run here, see §23.8 below; the other
          tests not run). The searches of the entries above were repeated in
          the sources of every package and of `tessera/build`, outside tests.
          The section's status does not change: the mechanisms are in
          `tarwin-hv`, and no kernel runs a guest.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "27162-27167")

        DocMarkdown(#"""
        Closed since 2973, a correction of the entries above: the
            composition's README no longer lists `TarwinHV` as not compiling in
            the kernel profile (`tessera/build/tarwin-kernel/README.md:88` to
            `:91` names `TarwinNet` as the one module left), and the kernel
            image build lists `TarwinHV` and `TarwinHVCalls`
            (`tessera/build/tarwin-kernel/build-kernel.sh:144`, `:145`). No
            source of the kernel composition imports either, so the link keeps
            none of it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "27168-27175")

        DocMarkdown(#"""
        Closed in part, the first of the **Gaps** above ("nothing in
            `tarwin-hv` calls the x64 or rv64 guest-entry routines yet"): the
            VMX machine monitor enters guests through the architecture
            package's `tarwin_x64_vmx_run`
            (`tarwin-hv/tests/VMXMachine/Monitor.swift:38`, `:149`; its
            `build.sh` assembles `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S`),
            and admits an idle virtual CPU with `begin(_:interruptPending:)`
            (`Monitor.swift:603`; HV-023), so both have run on a VMX processor,
            in a test composition. `tarwin_x64_svm_run` and
            `tarwin_rv64_guest_run` are still named by their own packages and
            probes only, `runIdleAwareCpu` (`Native.swift:58`) still has no
            caller outside tests, and aarch64 still has no guest-entry routine
            (no symbol of `tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Entry.S`
            enters a guest).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "27176-27189")

        DocMarkdown(#"""
        §23.3, the calls. **Gap, stands.** The conformers of
            `VirtualMachineCallContext` (`MachineCalls.swift:29`) and
            `RegisterCallContext` (`IntegerCalls.swift:8`) are the fuzzer's
            `MachineRecorder`
            (`conformance/fuzz/Sources/HypervisorFuzz/MachineContext.swift:23`),
            the package's two fixtures, its hosted port test's `HostedContext`
            (`tarwin-hv/tests/TarwinHVPortTests/HostedKernel.swift:173`) and,
            new since 2973, LibTessera's test kernel `HvContext`
            (`libtessera/Tests/LibTesseraNativeTests/HypervisorKernel.swift:213`).
            None is in a kernel: neither `tessera/build/tarwin-kernel` nor
            `tessera/build/tarwin-hosted` names `VirtualMachine` or
            `VirtualCpu`, and the conformance guest's System calls cases
            compose no hypervisor provider, so the eleven calls
            (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:151` to
            `:161`) are refused as unknown by every kernel that boots.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "27190-27204")

        DocMarkdown(#"""
        §23.3 ("CPU feature set"), new since 2973: on x64 the create
            call's feature word is the set of feature groups `X64GuestFeatures`
            (`tarwin-hv/Sources/TarwinHV/X64GuestFeatures.swift:9`; HV-030,
            recorded in section 24), which `X64GuestCpuid` and `VMXGuestCpu`
            honour (`X64GuestCpuid.swift:37`, `VMXGuestCpu.swift:159`). On
            aarch64 and rv64 the word still has no meaning (HV-005 leaves it to
            each architecture and neither has defined it), so a guest there is
            shown whatever the run path of that architecture will pass through,
            and there is no such run path to say what that is.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "27205-27213")

        DocMarkdown(#"""
        §23.1 ("requires the entitlement `tessera.hypervisor` ... or the
            `Hypervisor` resource"). **Gap, stands:**
            `virtualMachineCreationPermitted`
            (`tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift:21`)
            is still called by nothing; `admitGuest`, `admitVcpu` and
            `GuestCapabilities` are named outside `tarwin-hv` and tests only by
            the conformance guest's limit case
            (`conformance/guest/Sources/GuestCases/Limits.swift:558`, `:563`,
            `:572`), which passes the permission as a constant.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "27214-27222")

        DocMarkdown(#"""
        §23.1 ("EL2 with VHE", "VMX root or SVM host mode", "HS-mode").
            Stands as written: the linked kernel enters the VHE host regime on
            aarch64 and checks the read-back
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:69`
            to `:85`); on x64 no source outside tests and the VMX machine
            monitor executes VMXON or sets `EFER.SVME`; on rv64 the only
            non-test writes of `hedeleg` and the other hypervisor CSRs are
            those that put back what a suspended hart had
            (`tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S:1878`), and
            nothing writes `hgatp`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "27223-27232")

        DocMarkdown(#"""
        §23.3, the exits. Stands: `.reset` is produced by nothing
            (`ExitWire.swift:19` encodes it, `ProgramState.swift:66` accepts
            it); `.shutdown` on x64 only (`SVMHost.swift:454`,
            `VMXGuestCpu.swift:1010`); `armSystemExit` and `rvSystemExit`
            (`SystemExit.swift:4`, `:28`) have no caller outside tests;
            `.debug` on SVM only (`SVMHost.swift:493`); the VMX exception
            bitmap is written as zero (`VMXGuestCpu.swift:447`), so "guest
            exception the VMM asked to see" has no way to be asked (open
            question 22).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "27233-27241")

        DocMarkdown(#"""
        §23.3 `dirtyLog`, §23.4 and §23.5. Stand: `DirtyRing`,
            `X64TscScaling`, `GuestClock`, the virtual timers of aarch64 and
            rv64 (`ArmVirtualTimer.swift`, `RVVirtualTimer.swift`), the AIA
            guest interrupt file and `Assignment` (`Assignment.swift:5`) are
            named by no source outside `tarwin-hv` and tests; the VMX run path
            writes a TSC offset (`VMXGuestCpu.swift:445`) and no multiplier,
            and neither APICv nor posted interrupts; `tarwin-hv`'s hosted port
            still answers `assignDevice` by recording the slot's name
            (`HostedKernel.swift:280`), with the hosted machine's assignment,
            direct-injection, confidential and nested models (entries of 4354,
            5259 and 6370 above) still named only inside `tarwin-arch-hosted`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "27242-27252")

        DocMarkdown(#"""
        §23.7. **Gap, stands:** `HypervisorPresence`, `ParavirtualClock`,
            `StealTimeClock`, `StealTimeAccount`, `ParavirtualKick` and
            `paravirtualSpinStep` (`Paravirtual.swift:462`, `:24`, `:244`,
            `:144`, `:264`, `:540`) are named by no source outside `tarwin-hv`
            and its tests. No kernel that boots under QEMU or tvmm asks whether
            it is a guest.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "27253-27258")

        DocMarkdown(#"""
        §35 `TARWIN-H0001`, new since 2973: the report of a hypervisor
            operation refused for a missing feature is made from an `HvError`
            or a `VirtualObjectCreateOutcome`
            (`tarwin-trace/observe/Sources/TarwinObserveSites/SecurityDiagnostics.swift:75`,
            `:82`). `TarwinObserveSites` is imported by its tests only, so no
            refusal of §23.6 is reported by a kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "27259-27264")

        DocMarkdown(#"""
        §33 rule 5. **Gap, stands:** tvmm still reaches the calls through
            its own `TvmmNativeHypervisor`
            (`tvmm/Sources/TVMM/HypervisorCalls.swift:78`, made at
            `tvmm/Sources/TVMMLinux/HostMachine.swift:212`), not through
            LibTessera's hypervisor domain.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "27265-27269")

        DocMarkdown(#"""
        §23.8 ("MMIO exit round trip to the VMM and back | ≤ 2 µs",
            "Hypercall handled in the kernel | ≤ 0.5 µs", "Guest CPU-bound
            performance | ≥ 98% of bare metal"). **Gap, with a first
            measurement.** One test measures an exit on Tarwin's run path:
            `vmxRunPathExitBenchmark`
            (`tvmm/tests/TVMMTests/VmxMonitorGate.swift:33`) times a CPUID exit
            handled in the monitor and a port write that goes to the VMM and
            back, and asserts no bound. Run here three times at 6591 (monitor
            image built with `tarwin-hv/tests/VMXMachine/build.sh`, QEMU 6.2
            with KVM and nested VMX on a shared virtual machine, load average
            about 8): 314,387, 327,279 and 318,848 ns for the exit handled in
            the monitor, and 478,584, 348,894 and 354,363 ns for the round
            trip. These are five orders of magnitude over the targets and say
            nothing of them: every VM entry of the monitor is emulated by the
            host's KVM, the round trip includes the gate's shared-memory hop
            in place of a system call (the test's own comment), the exit
            measured is a port write and a CPUID, not an MMIO access and a
            hypercall, and the machine is not a reference device (§34.2). The
            first passing of the run is evidence for the entry of 2620, which
            was "Not run for this audit": the monitor served, and tvmm drove
            `VMXGuestCpu` through 20,000 CPUID exits handled in the
            monitor and 2,001 port exits to the VMM, each of the kind the test
            expects. The Linux boot of that entry
            (`linuxGuestBootsOnTheVmxRunPath`) was not run. Nothing measures
            guest CPU-bound performance, and SVM, aarch64 and rv64 have no
            measurement of any kind.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "27270-27295")

        DocMarkdown(#"""
        **Gap, new (§8.1 rule 2):** `TarwinHV` does not compile with
            `-no-allocations` since HV-030
            (`tarwin-hv/Sources/TarwinHV/X64GuestFeatures.swift:26`, `:50`);
            section 8 has the entry. The statement of the entry of 2973 that
            `check-profile.sh` passes is of 2916.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "27296-27300")

        DocMarkdown(#"""
        Folded at 9598 (HV-031, the change of 9537; read,
          `VMXGuestCpuTests` and the `vmx-guest` fuzz tests run), §23.3. Four defects of the Intel run
          path that the `vmx-guest` fuzz target had listed as open are
          corrected in `tarwin-hv/Sources/TarwinHV/VMXGuestCpu.swift`: an NMI
          whose delivery an exit cut short is injected again with blocking by
          NMI, STI and MOV SS cleared (`:739` to `:745`); INIT marks the
          interruptibility state reset and the next run writes zero
          (`blockingReset`, `:277`, `:1127` to `:1130`); R8 to R15 are words 7
          to 14 of the register save area; and a paravirtual clock or
          wall-clock record at an address that is not a multiple of four is
          refused with #GP (`Paravirtual.swift:372`). Section 23.3 says
          nothing of NMI blocking, INIT or the records' alignment, so the row
          is where each is chosen, as §1.4 rule 1 asks.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "27301-27313")

        DocMarkdown(#"""
        **Finding, the fuzz harness's owner's to fix:** the harness still
            treats the four as open, so its test fails on main; section 34
            has the entry of this sequence.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "27314-27316")

        DocMarkdown(#"""
        Folded at 12129 (the change of 12102; read, tests not run), §23.4's
          TSC scaling. The hosted virtualization unit now scales a guest CPU's
          counter by a fixed-point multiplier with 32 fractional bits before
          applying its virtual offset, in wrapping counter arithmetic
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Virtualization.swift:712`
          to `:724`). `setCounterScaling` refuses a zero multiplier, a machine
          built without the feature, a confidential guest whose construction is
          closed, or a CPU while it runs (`:727` to `:739`). **Gaps:** this is
          the hosted model's mechanism only. The hardware x64 implementations
          and the guest-capability composition gaps of §23 stand; no target
          hypervisor run used the scaling here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "27318-27328")

        DocMarkdown(#"""
        Folded at 13119 (HV-032, the change of 13117; read, tests not run),
          §23.5's all-or-nothing device-assignment isolation. `Assignment.assign`
          (`tarwin-hv/Sources/TarwinHV/Assignment.swift:20` to `:83`) now unwinds a
          refused installation before answering: MMIO isolation, posted-interrupt
          routing, nested DMA translation and the lease are removed in reverse
          order. A teardown step that itself fails stops the sequence at exactly
          that partial state; the slot remains owned and never active so `release`
          or final object teardown can continue the same reverse-order teardown
          (`:37` to `:57`). **Gaps:** the mechanism is host/package evidence, not a
          device assignment on hardware or a linked-kernel composition; §23.5's
          nested translation, posted-interrupt and MMIO isolation requirements
          remain unproven end to end.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "27330-27341")

    }
}
