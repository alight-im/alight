import DocKit

/// Specification audit for §26, Power and thermal management. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 29105–30034.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§26 Power and thermal management — Mechanism", path: "tarwin/spec-audit/systems/26-power-and-thermal-management")
enum Section26PowerAndThermalManagementAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 29105–30034. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "29105-30034")
            .docAttribute("audit-source-sha256", "dd20e284a4d727ea1a26e3fa352d1cc0d69a89ecea0aceeb2471809c023c8170")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16174; read, not run), §26.4. Thermal state
          publication revises the serialized power writer's last valid PowerInfo sample
          rather than reconstructing it: only the visible band, machine-wide throttle
          and update time change, power-service facts are preserved, absent baselines,
          out-of-range throttles and regressing Boot times change nothing, and readers
          are notified only after a coherent page (PW-129). Power-port test layout
          normalisation at 16193 changed no rule. No native power-state or endurance
          acceptance is claimed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "29107-29114")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15897, 15981, 15993 and 16127; read, not
          run), §26.1 and §26.2. Deep timer idle evidence now fails closed when
          deadline state is unproven, so idle selection does not confuse absence of
          evidence with an infinite sleep. Terminal power-off/reset primitives are
          exact on rv64 SBI and x64 ACPI, hosted memory catalog power-cycle conformance
          exercises state replacement, and hosted conformance now covers wake and
          thermal policy paths. The power-port test-tree normalisations of 16131, 16132
          and 16136 are mechanical and add no behavior. No board power plane or
          physical thermal actuator evidence changed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "29116-29124")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15792, TH-004 and TH-005; read, not
          run), §26.4. Thermal propagation is now multi-cluster and ordered as
          the section requires: every live frequency cluster's governor/actuator
          step is committed before any cluster's scheduler-class enforcement is
          installed. Compact scheduler cluster numbers index fixed slots, a
          round follows only the live-cluster list, a missing frequency program
          is propagated as an unenforced zero ceiling, and placement headroom is
          the direct newest-decision read. Frequency-enforcement evidence is
          refreshable: late positive evidence lifts exactly the escalation and
          lost evidence reinstates it, while the process-visible measured thermal
          band remains sensor-derived and unchanged decisions publish nothing
          (`tarwin-power/thermal/Sources/TarwinThermal/Propagation.swift`). Host
          tests only; no actuator hardware or kernel power composition ran it.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "29126-29139")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15738, PW-128; read, not run),
          §26.2. `HostedWakeSources.interrupt` now reads the armed token before
          anything else: an interrupt of the running machine costs one atomic
          load and is never scanned against wake lines, while line matching
          happens only when a suspend is armed. The token already read is handed
          to the gate signal, so a disarm landing between load and signal is
          safe (`tarwin-power/Sources/TarwinPowerHosted/HostedSuspendPlatform.swift`).
          The hosted benchmark holds interrupt cost level from 8 to 512 wake
          lines. Host evidence only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "29141-29149")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15709; read, not run), §26.4.
          Thermal enforcement evidence lands in energy scheduling: the energy
          coordinator's scheduling behavior under thermal pressure is exercised
          against the enforcement composition
          (`tarwin-sched/energy/Sources/TarwinSchedEnergy/EnergyCoordinator.swift`).
          Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "29152-29157")

        DocMarkdown(#"""
        Folded at 15604 (the change of 15594; read, not run), §26.1. The
          conformance guest's power suite lands the connected-standby case
          itself: the same suspend machine offered as a mobile platform with
          `connectedStandbySupported`, a `StandbyPolicy` maintenance budget and
          spurious limit, entries counted on idle-phase entry by request or
          maintenance-done, maintenance wakes on the timer, exactly one exit to
          Running, and the residency and trace counters captured for the strict
          behavior-health envelope
          (`conformance/guest/Sources/GuestCases/Power.swift:404` to `:570`,
          the `power.connected-standby` case at `:570`). Round 109's fold of
          15461/15462 anticipated this case; it is the change of 15594 that
          lands it. Guest-harness evidence; no platform power driver stands
          behind it in a kernel. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "29159-29171")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15514, 15413, 15461 and 15462; read,
          not run), §26.4. The new `tarwin-power/thermal` package propagates
          thermal pressure: zone evaluations map to enforcement bands
          (`tarwin-power/thermal/Sources/TarwinThermal/Pressure.swift:8` to
          `:39`) with a broadcaster and event wire, and the scheduling half
          lands in `tarwin-sched/energy` (the §12 entry). The conformance
          guest's power suite gains the connected-standby case and strict
          behavior-health envelopes (the §34 entry). Host-tested composition;
          no platform power or thermal driver stands behind it in a kernel. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "29173-29182")

        DocMarkdown(#"""
        Folded at 14096 (the change of 14010, PW-122; read, not run), §26.4
          rule 1's first enforcement step. `KernelThermalSpace.evaluateAndApply`
          (`tarwin-power/power-kernel/Sources/TarwinPowerKernel/KernelThermalSpace.swift`)
          stores one evaluation as the state in force and, before releasing the
          thermal lock, calls the machine requirement `powerApplyThermalState`;
          the requirement is contracted to refresh every serialized cluster
          governor with that same evaluation, with actuator refusal already
          fail-closed to a zero maximum. The package test exercises two clusters,
          Nominal/Serious/Critical transitions, actuator refusal and capacity
          scaling. **Gap:** the only conformer of the new machine requirement is
          the package test host (`PowerThermalCallTests/Host.swift`); no linked
          kernel composition or production machine implements it. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "29184-29196")

        DocMarkdown(#"""
        Folded at 13729 (the change of 13699; read, not run): the acceptance
          syscall inventory now tracks `powerSleep` at 67952. This is conformance
          bookkeeping only; it neither implements sleep entry nor composes power
          policy, clocks, wake sources and device recovery. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "29198-29201")

        DocMarkdown(#"""
        Folded at 13693 (the change of 13680; read, not run): the thermal
          throttle test expectation now matches the TS-148 class-band outcome in
          which Default and UserInitiated share the cap, so unclassified work cannot
          escape a thermal step by staying unclassified. This is a correction of package
          test evidence, not a new production mechanism or composition. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "29203-29208")

        DocMarkdown(#"""
        Folded at 13659 (the changes of 13570 and 13650; read, not run): the power
          implementation decisions PW-112 through PW-119 are now central rather than
          package-only. They record the train-private power calls and kernel-space
          mechanisms for polling-CPU policy, cluster frequency ceilings, paged
          process-energy accounts, synchronous sleep and shutdown transitions,
          sleep wake-source arming and serialized recovery. The corresponding
          `KernelPowerPolicySpace`, `KernelEnergySpace` and `KernelWakeSourceSpace`
          mechanisms are present in `tarwin-power/power-kernel`, but their machine
          requirements still default to honest refusal or no-op and no linked kernel
          composition exposes the calls. The strict-memory-safety annotations of
          13650 are hygiene evidence only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "29210-29220")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13429, 13452 and 13492; read, not run):
          `KernelPowerPolicySpace.recoverSleep` and `recoverShutdown` are serialized
          recovery continuations for degraded sleep/shutdown transitions (PW-119),
          using the same pinned controller, board-operation adapter and lock order
          as the initial transition and carrying no new user authority; the hosted
          scheduler port now exposes cluster-frequency control and the machine
          interrupt mask as the frequency-control and preemption-measurement
          hardware surfaces (AH-082). Both are package/host conformances: no kernel
          composition calls the recovery entries after a degraded answer, and no
          target platform uses the hosted frequency port. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "29222-29231")

        DocMarkdown(#"""
        §26.1: `tarwin-power/Sources/TarwinPower/SystemSleep.swift:3`; the state
          table and connected-standby maintenance phases `PowerState.swift`. §26.2:
          `Wake.swift:9`, `WakeSources.swift`. §26.4: `Thermal.swift:2`; thresholds
          from firmware trip points `ThermalFirmware.swift`. §26.5:
          `EnergyLedger.swift:6`. §34.1 Power suite: the cycle runner, the
          `SuspendPlatform` boundary and the `power.10000-cycles` counter record
          `SuspendCycleSuite.swift`.
          The kernel side of `Power.read`, `WakeLock.acquire` and
          `Power.scheduleWake` (authority, timeout policy, completions):
          `PowerCalls.swift`.
          The provider's `PowerCallContext` over that backend (one pinned
          `PowerCallState`, a `PowerCallBridge` per trapping process):
          `tarwin-power/Sources/TarwinPowerCalls/PowerCallBridge.swift`.
          CPU idle states ("CPUs in their deepest idle state", and the states
          §12.7's governor chooses from), read at 2529:
          `tarwin-power/Sources/TarwinPower/IdleStates.swift` (`CPUIdleStateSet`
          from devicetree `idle-states`, ACPI `_LPI` or `_CST`; `suspendState`;
          `IdleResidencyBook`) and `schedulerStates` in
          `SchedulerPowerPolicy.swift`, which hands the same table to
          `selectIdleState`. Devicetree `idle-states` and `thermal-zones` are
          decoded by `deviceTreeIdleStates` and `deviceTreeThermalZones`
          (`tarwin-power/Sources/TarwinPowerFirmware`, PW-060 to PW-062), tested
          on encoded trees. Gap: nothing decodes ACPI `_LPI`, `_CST` or thermal
          objects into those values (closed at 2732, last entry of this
          section), no kernel composition calls the devicetree
          decoders with the boot tree. x64 has the MWAIT entry:
          `tarwin-arch-x64/Sources/TarwinArchX64/MonitorWait.swift`
          (`x64MonitorWait`; AX-053; `tests/MonitorWaitProbe/run.sh`, which
          needs QEMU 8.2 or later and cannot run the waits that hold the
          interrupt pending on this machine); states entered through an I/O
          port are not written. aarch64 has the entry:
          PSCI `CPU_SUSPEND` with context save and restore,
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64/PSCISuspend.swift`
          (`ArmPSCIClient.enterIdle`; AA-056;
          `tests/FirmwareIdleProbe/run.sh`). rv64 has it too: SBI HSM
          `hart_suspend` with context save and restore,
          `tarwin-arch-rv64/Sources/TarwinArchRv64/HartSuspend.swift`
          (`enterRvFirmwareIdle`; AR-061; `tests/FirmwareIdleProbe/run.sh`,
          which needs QEMU 9.2 or later). Gap: no idle loop calls any of the three; the
          linked kernels still idle in `wfi` and `hlt`.
          The hosted machine does enter states: `installIdleStates`,
          `enterIdleState` and `enterSelectedIdleState` in
          `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/IdleStates.swift`
          (AH-028, `IdleStateTests`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "29233-29276")

        DocMarkdown(#"""
        Gap: no kernel composition links `TarwinPowerKernel` yet, so the power
          system calls do not run in a booted kernel. The kernel side exists
          (PW-080 to PW-085): `KernelPowerContext`
          (`tarwin-power/power-kernel/Sources/TarwinPowerKernel/KernelPowerContext.swift`)
          is the `PowerCallContext` over the native call context and
          `KernelPowerSpace` (`.../KernelPowerSpace.swift`) owns the WakeLock
          objects, the table and the wake alarms; what remains is a composition
          whose machine conforms to `PowerCallMachine`, registers `PowerCalls`
          for 86, 87 and 134, and routes kind `wakeLock` from `destroy`,
          `lastHandleClosed` and `objectInfo`, cancelled wake operations and its
          wake-capable timer to the space. Tests:
          `tarwin-power/power-kernel/Tests/TarwinPowerKernelTests`.
          Unstated and decided: the WakeLock `Object.info` record (PW-084), the
          payload of a wake's completion (PW-085) and that a lock stops holding
          power at the kernel's next settle after its last handle closes (PW-081).
          §9.4 `Power` resource and §10.5 rule 2 (dedicated polling CPU "through
          the `Power` resource's policy"), read at 2483: authority from the
          registered resource `tarwin-power/Sources/TarwinPowerPolicy/Authority.swift`;
          polling allowances, one transition at a time, wake-source selection,
          wake-lock revocation and the per-cluster frequency ceiling
          `PowerResourcePolicy.swift`; the `RingPollingPolicy` that tarwin-ipc's
          `grantRingPolling` asks, and revoking and re-granting around a transition,
          `RingPolling.swift`. Gap: no kernel composition pins the policy or calls
          `grantRingPolling` with it, and no system call reaches it (open
          question 9).
          On the three QEMU machines the conformance guest implements
          `SuspendPlatform` (`conformance/guest/Sources/GuestCases/Power.swift`,
          hardware in `conformance/guest/Sources/GuestPlatform/Idle.swift`) and
          `conformance/check-power-guest.sh` runs the 10,000 cycles of §34.1 there:
          secondaries parked in WFI/HLT and resumed by IPI, the boot processor idle
          until its wake timer interrupt. `power.wake` (`GuestCases/PowerWake.swift`)
          wakes the same machines by a timer flagged as a wake source and by a
          wake-capable device's interrupt (PL031 via GICv3, Goldfish RTC via PLIC,
          HPET via I/O APIC), with the line enabled only while its registration is
          armed; `power.thermal` (`GuestCases/PowerThermal.swift`) runs the §26.4
          policy from zone samples to the programmed frequency ceiling and the
          service a `SchedulerHeart` gives each class.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "29277-29313")

        DocMarkdown(#"""
        §26.3 ("On system suspend, the kernel asks DeviceKit to suspend devices
          in dependency order and resumes them in reverse order"), read at 2456:
          the order is planned by `planSuspend`
          (`tarwin-power/Sources/TarwinPower/PowerPlane.swift:26`, called from
          `SystemSleep.swift:45`); the runtime-idle decision of DeviceKit.md
          section 16.2 (idle delay, power assertions) is
          `tarwin-device/Sources/TarwinDeviceKit/Power.swift:29`. The kernel side
          of the request is `tarwin-power/Sources/TarwinPowerDevices`: the plane
          from the device registry (`DevicePowerPlane.swift`), one suspend or
          resume request per device with bounded waits and the measured phase
          times (`DeviceSleepDriver.swift`, `DeviceSleepRequests.swift`). Gap: no
          composition implements `DeviceManagerLink` over the manager's
          `DeviceRoot`, and no device manager reads the requests. Gap: the one
          driver with a system-sleep path, the xHCI host
          (`drivers/usb/Sources/UsbHost/Power.swift:267`), is called by no device
          manager or `SuspendPlatform`; the only callers of `suspendController`
          and `resumeController` are its own tests, and nothing applies the
          runtime-idle decision to its `suspend(slot:remoteWakeup:)`.
          DeviceKit.md section 16.3's 300 ms bound is measured by
          `DeviceSleepDriver.times` and has not run on a reference device.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "29314-29333")

        DocMarkdown(#"""
        At 2516 the hosted machine suspends
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Suspend.swift`,
          AH-022): secondary CPUs parked by a maskable interrupt within a bound,
          memory self-refresh, wake-capable lines, a wake alarm, and
          `HostedSuspendHardware` (`:381`) with the hardware members of
          `SuspendPlatform`. `HostedSuspendPlatform` in
          `tarwin-power/Sources/TarwinPowerHosted` (PW-063) is the conformer over
          it, with the wake alarm and wake-capable lines signalling the wake gate,
          and `tests/TarwinPowerHostedTests` runs admission, the plane, the gate
          and the cycle runner over a multi-CPU machine. **Gap:** no hosted kernel
          composition builds it into a running kernel (its device plane is the
          test's, and nothing calls it from a `Power.setPolicy` request); the
          other conformers remain the conformance guest's two (`conformance/guest/Sources/GuestCases/Power.swift:18`,
          `PowerWake.swift:20`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "29334-29347")

        DocMarkdown(#"""
        At 5173 (PW-086 to PW-088; `ClockedSuspendTests` run here, 10 tests
          passed) the suspend path takes the kernel's timers and tells the clocks.
          `SuspendPlatform.timersOwed()`
          (`tarwin-power/Sources/TarwinPower/SuspendCycleSuite.swift`) is the
          `SystemSleepTimers` fold a platform owes a sleep, and
          `SystemSleep.admit(_:on:…)` and `runSuspendCycles` admit against it.
          `HostedClockedSuspendPlatform`
          (`tarwin-power/hosted-clocks/Sources/TarwinPowerHostedClocks/ClockedSuspendPlatform.swift`)
          is `HostedSuspendPlatform` over `HostedTimekeeper`: Boot time and the
          alarm's counter value come from the published clocks, and the boot
          CPU's idle runs inside `HostedTimekeeper.sleep`, so `Monotonic` does
          not advance over it and `Boot` does (§17.1). This closes "the suspend
          path of `tarwin-power` ... tells no clock that the system slept" and
          "builds no `SystemSleepTimers`" of the §17 entries for the hosted
          platform. **Gaps that remain:** the tables in the tests are one
          `OneShotTimers` queue and two words standing for a timer-object table,
          not `KernelTimerSpace`; the hosted kernel
          (`tessera/build/tarwin-hosted`) still constructs neither the
          timekeeper nor this platform, and the native kernel has no sleep path.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "29348-29366")

        DocMarkdown(#"""
        At 5245 (PW-089, PW-090; `MachineFormTests` run here, 8 tests passed)
          the two facts §26.1 and §26.4 rule 3 hang on the kind of machine have
          a source. `MachineForm` (`tarwin-power/Sources/TarwinPower/MachineForm.swift`)
          is read by `deviceTreeMachineForm` from the root's `chassis-type` and
          by `fixedAcpiMachineForm` from the FADT's preferred profile
          (`tarwin-power/Sources/TarwinPowerFirmware/MachineForm.swift`);
          `SystemSleep.init(…form:)` offers connected standby on mobile forms and
          `ThermalZones.evaluate(now:form:)` applies skin zones on handheld ones.
          This answers "nothing derives it from the machine" and "nothing takes
          it from the machine's description" above for the decoders.
          **Gaps that remain:** no kernel composition calls either reader (the
          native kernel builds no `SystemSleep` or `ThermalZones`), the QEMU
          device trees carry no `chassis-type`, and no reference device's
          description has been read.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "29367-29380")

        DocMarkdown(#"""
        Gap: no suspend or wake on a reference device. No board implements
          `SuspendPlatform`, so memory self-refresh, device power states, drain and
          wake by network pattern have not run on hardware; the emulated machines
          have a wake timer and one alarm device and no network device, so a pattern
          is matched and its arming refused there, never used to wake.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "29381-29385")

        DocMarkdown(#"""
        Gap: no thermal policy on a reference device. The emulated machines have
          no temperature sensor and no frequency actuator: `power.thermal` supplies
          the temperatures and records the frequency it was told, so firmware zones,
          sensors, actuators and skin temperature have not run on hardware.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "29386-29389")

        DocMarkdown(#"""
        At 2620 (landed at 2606), §26.1 (suspend-to-idle: "CPUs in their
          deepest idle state") with the Power suite of §34.1 ("10,000
          suspend-resume cycles per reference device"): the conformance guest's `power.10000-cycles` case now idles
          every processor in the state the machine's firmware gives as deepest
          (PSCI `CPU_SUSPEND` standby on aarch64, SBI `hart_suspend` on rv64
          from SBI 0.3, the processor's own wait on x64) and records each stay
          in an `IdleResidencyBook`
          (`conformance/guest/Sources/GuestCases/Power.swift:257`, `:348`,
          `:419`). It is suspend-to-idle on an emulator through the guest's own
          `SuspendPlatform`; no device is suspended by a driver and no reference
          device is involved, so the §34.1 suite is not met by it. Not run for
          this audit.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "29390-29401")

        DocMarkdown(#"""
        Re-read clause by clause at 2719, each operation searched for its
          callers outside `tarwin-power` and outside tests. What follows adds to
          the entries above; nothing above was found wrong.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "29402-29404")

        DocMarkdown(#"""
        §26.1, "Tarwin does not hibernate": present by absence.
            `SystemPowerState` has the four states of the table
            (`tarwin-power/Sources/TarwinPower/PowerState.swift:3`), `SleepMode`
            the two sleeping ones (`SystemSleep.swift:3`), and no source of any
            package writes memory to storage as a resumable image ("hibernat"
            occurs once, in that file's comment). "Connected standby ... on
            mobile devices": a capability given when `SystemSleep` is built,
            false unless stated (`SystemSleep.swift:43`, refused at `:85`,
            PW-004). **Gap:** nothing derives it from the machine; outside tests
            no source names `connectedStandbySupported`. "Off": `SystemShutdown`
            (`Shutdown.swift:23`) over the same plane, reached for the `Power`
            resource holder by `TarwinPowerPolicy/PowerResourcePolicy.swift:244`.
            **Gap:** nothing calls either (open question 9), and no port's
            power-off primitive is given to it. "Devices are required to sustain
            suspend-to-idle with low drain" is a requirement on hardware with no
            figure; no drain has been measured (the package's README says so).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "29405-29420")

        DocMarkdown(#"""
        §26.2, "network packets matching registered wake patterns": the
            registration and the match exist (`WakeSources.swift:1`, `:12`,
            `activate(id:rawPacket:)` `:474`). **Gap:** no network driver and no
            source of `tarwin-net` registers a pattern, arms one in a device or
            hands a received packet to `activate`; its only callers are the
            conformance guest's (`conformance/guest/Sources/GuestCases/PowerWake.swift:538`),
            which supply the packet themselves. "`WakeLock` objects ... keep the
            system or a subsystem awake": `WakeScope` (`Wake.swift:1`), system
            admission by `preventsSystemSleep` (`:451`), one slot's by
            `preventsSleep` (`:455`). "each is attributed to its process, and the
            power service sees who holds what": `WakeHolder` (`:73`) and
            `forEachHolder` (`:425`). **Gap:** the only caller of `forEachHolder`
            is the conformance guest (`PowerWake.swift:485`); no call gives the
            list to the power service (open question 9).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "29421-29434")

        DocMarkdown(#"""
        §26.4 rule 1, "Thermal zones come from firmware tables and from
            sensor drivers": both origins are registrations of one registry
            (`ThermalZones.swift:1`, `register` `:214`, `record` `:245`).
            **Gap:** outside tests the registry is built only in the conformance
            guest (`GuestCases/PowerThermal.swift:224`), which calls its own
            zones sensor-driver zones and supplies their temperatures. DeviceKit.md
            section 14.2 has the policy consume the `Thermal` family "through the
            power service"; `Thermal` is a name in the driver API catalogue
            (`tarwin-device/Sources/TarwinDeviceKit/DriverAPICatalog.swift:36`)
            with no driver of that family under `drivers/`, and no call carries a
            zone or a sample from the power service to the registry (open
            question 9). The order of the rule is PW-001 (Fair: frequency only;
            Serious: `Background` and `Utility`; Critical: `UserInitiated`), in
            `ClusterGovernor.reserve` (`Thermal.swift:165`) and in
            `thermalThrottlePolicy` (`SchedulerPowerPolicy.swift:25`). Since
            TS-148 the scheduler enforces the `UserInitiated` cap for `Default`
            work as well (`tarwin-sched/Sources/TarwinSched/PowerAndBalance.swift`),
            so unclassified work cannot escape that step by staying unclassified;
            the choice is recorded under question 18. On the
            hosted machine the zones reach the frequency pass since 2719
            (TS-123, section 12 above).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "29435-29455")

        DocMarkdown(#"""
        §26.4 rule 2, "Processes see the thermal state ... through
            LibTessera": the state is the thermal word of the power page
            (`PowerPage.swift:47`), which LibTessera reads without a call
            (`libtessera/Sources/LibTesseraNative/Power.swift:9`, `:58`).
            **Gap:** nothing publishes the kernel policy's band there. The page
            is written in two places outside tests: the conformance guest, and
            `drivers/mac-power` (`Sources/MacPowerDriver/Driver.swift:7`, `:74`),
            whose band is the Mac host's own thermal state
            (`Sources/MacPowerHost/Host.swift:24`), not a `ClusterGovernor`'s.
            16-libtessera.md has the power service publish the page (`:1842`,
            `:2403`), so the service needs the band from the kernel, and no call
            gives it (open question 9).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "29456-29467")

        DocMarkdown(#"""
        §26.4 rule 3, "Skin-temperature targets apply to handheld devices,
            including when they are docked": skin zones count when the machine
            is handheld, a handheld with no skin zone is Critical, and being
            docked is not an input, so it changes nothing
            (`ThermalZones.swift:293`, `:321`). **Gap:** `handheld` is the
            caller's argument and the only non-test caller is the conformance
            guest, which passes both values; nothing takes it from the machine's
            description.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "29468-29475")

        DocMarkdown(#"""
        §26.5: "CPU energy from the energy model and its run time per
            frequency" is `EnergyLedger.switchCPU` (`EnergyLedger.swift:206`),
            called at dispatch, at an observed frequency change and at idle, over
            `CPUEnergyModelSet` (`CPUEnergyModel.swift:82`, lookup `:120`: exact
            operating points, a frequency not in the model counted as unmodelled
            time, PW-024, PW-026). "GPU, display and radio energy reported by
            drivers" is `EnergySource` (`EnergyLedger.swift:6`) with
            `bindCounter` (`:227`) and `report` (`:246`). "The power service
            exposes it for battery usage reporting" is `sampleActiveAccounts`
            (`:299`, PW-023). **Gaps:** none of it has a caller outside the
            package's tests. No scheduler composition calls `switchCPU` (the
            dependency runs from `tarwin-power` to `tarwin-sched`, so it is the
            kernel composition's to do, and neither `tessera/build/tarwin-kernel`
            nor `tessera/build/tarwin-hosted` does); nothing fills a
            `CPUEnergyPoint` table from the device tree's energy-model properties
            or ACPI, which §12.6 rule 1 names as the model's source; no driver
            under `drivers/` reports a counter (searched for `bindCounter`,
            `EnergySource` and "microjoule"); and the call that gives the accounts
            to the power service is `Power.energyAccounts` of bank `0x10950`
            (PW-115, `PowerEnergyCallTests`); nothing composes `KernelEnergySpace`
            into a kernel or opens accounts for real processes. The conformance guest has no
            energy case, and §34.1's Power row does not ask for one.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "29476-29497")

        DocMarkdown(#"""
        DeviceKit.md section 23's milestone D5 has "1,000 suspend–resume
            cycles" as its exit test, §34.1 "10,000 suspend-resume cycles per
            reference device". They are a milestone's exit and the release's
            suite, not the same measurement, so neither was changed; the
            runner's count is the lab's (`SuspendCyclePlan`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "29498-29502")

        DocMarkdown(#"""
        At 2732 (PW-064 to PW-068), §26.1 and §26.4 rule 1 ("Thermal zones
          come from firmware tables"): ACPI is decoded. The product
          `TarwinPowerACPI` reads, from the namespace `tarwin-device`'s
          interpreter holds, each CPU's `_LPI` (flattened with its processor
          containers' as platform-coordinated entry) or `_CST` into the tables
          the devicetree decoder fills (`acpiIdleStates`,
          `tarwin-power/Sources/TarwinPowerACPI/AcpiIdleStates.swift:107`), every
          `ThermalZone` with its `_CRT`, `_HOT`, `_PSV` and `_ACx` trips and its
          `_TZP` period (`acpiThermalZones`, `AcpiThermalZones.swift:38`), and a
          zone's `_TMP` (`acpiThermalTemperature`, `:98`). A read is refused
          whole rather than taken in part (PW-067). Tests
          `tests/TarwinPowerACPITests` over definition blocks compiled by `iasl`
          (`tests/AcpiFixtures`); `check-acpi-profile.sh` builds it as Embedded
          Swift for the three instruction sets. Not run for this audit.
          **Gaps:** the three functions are called only by the tests and by
          `profile/AcpiProfile.swift`; no kernel composition reads the machine's
          namespace with them, registers the zones or samples `_TMP` on the
          zone's period, as none calls the devicetree decoders. Cooling-device
          lists (`_PSL`, `_ALx`), `_TC1`, `_TC2`, `_TSP` and `_SCP` are not read
          (PW-068), so a fan is not driven from an ACPI zone; §26.4 names no
          cooling device, DeviceKit.md section 14.2 gives fans to `Thermal`
          drivers. The x64 MWAIT and rv64 SBI entries the decoded states name
          are written in the ports since 3012 and this request (AR-061, AX-053;
          first entry of this section); nothing passes a decoded state to them.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "29503-29526")

        DocMarkdown(#"""
        §26.5 at 3717 (PW-072 to PW-079): the energy model is read from
          firmware, closing "nothing fills a `CPUEnergyPoint` table" in the gap
          above. From the devicetree `deviceTreeOperatingPoints`
          (`tarwin-power/Sources/TarwinPowerFirmware/DeviceTreeOperatingPoints.swift:114`)
          reads the `operating-points-v2` tables; on ACPI `acpiPerformanceStates`
          (`tarwin-power/Sources/TarwinPowerACPI/AcpiPerformanceStates.swift:194`)
          reads each processor's `_PSS` into the tables `CPUEnergyModelSet`
          takes, with its `_PCT` registers, `_PSD` domain and `_CPC` (revisions
          1 to 3), and `acpiPerformanceLimit` (`:334`) evaluates `_PPC`. A state
          without stated power is left out of the model, and a malformed object
          refuses the read whole (PW-079). Tests `AcpiPerformanceStateTests`
          over `tests/AcpiFixtures/perf.asl` and `perf-defects.asl`, run for
          this entry, as was `check-acpi-profile.sh`. **Gaps:** both decoders
          are called only by tests and the profiles; no kernel composition
          builds the model from the boot tables or calls `switchCPU`, and no
          port programs the `_PCT` or CPPC registers or re-reads `_PPC` on its
          notification. A processor with `_CPC` alone has no energy model, as
          CPPC states no power. The `_PSS` fixtures are written for the tests,
          not taken from a machine.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "29528-29546")

        DocMarkdown(#"""
        §26.4, §26.5 at 2901 (AH-031, AH-043, folded at 2904, not read
          clause by clause): the hosted machine models cluster operating
          points, a per-cluster energy meter and thermal zones heated by what
          the CPUs draw
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/OperatingPoints.swift`,
          `Thermal.swift`). It is a model for host tests: it gives the thermal
          governor and the energy report something to run against and changes
          no finding about a target, where no sensor or meter driver is
          composed.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "29548-29556")

        DocMarkdown(#"""
        §26.5, §12.7 folded at 3028 (PW-072 to PW-075, the change of 2966;
          read, not run). A decoder of the device tree's operating points and
          idle states exists: `deviceTreeOperatingPoints` and
          `deviceTreeSchedulerPowerStates`
          (`tarwin-power/Sources/TarwinPowerFirmware/DeviceTreeOperatingPoints.swift`)
          give §12.7's energy model its per-cluster points from
          `operating-points-v2` and the capacity and power properties. **Gap
          that stands:** their only caller outside the tests is the kernel
          profile compile check (`tarwin-power/profile/FirmwareProfile.swift:45`,
          `:55`); no composition fills a `CPUEnergyModelSet` from firmware, and
          on ACPI (`_CPC`, `_PSD`) nothing decodes the same data.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "29557-29567")

        DocMarkdown(#"""
        Folded at 5609 (PW-091 to PW-094, the change of 5602; read, tests not
          run), §26.1 with §12.7 rule 2 ("The idle governor chooses CPU idle
          states"): what the governor chose can now be entered.
          `CPUIdleStateSet.enterIdle`
          (`tarwin-power/Sources/TarwinPower/IdleEntryPath.swift:143`) enters
          the chosen state over an `IdleEntryPort` (`:22`), waits in the
          architectural state in the same pass when the port refuses or
          firmware rejects the state, and withdraws a rejected state for that
          CPU (`IdleStateWithdrawals`, `:34`, at most 64 states per CPU). The
          ports are a nested package, `tarwin-power/power-ports`
          (`TarwinPowerPorts`): `ArmIdlePort` (WFI and PSCI `CPU_SUSPEND`),
          `RvIdlePort` (WFI and SBI `hart_suspend`) and `X64IdlePort`
          (MONITOR and MWAIT). **Gaps:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "29568-29580")

        DocMarkdown(#"""
        No source outside `tarwin-power` names `enterIdle`,
            `IdleEntryPort` or `TarwinPowerPorts`: the linked kernel's idle
            thread does not call it and `build-kernel.sh` does not list the
            module, so no processor of a linked kernel enters a state deeper
            than its architectural wait.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "29581-29585")

        DocMarkdown(#"""
        x64 (PW-094): a `_CST` state entered by reading a
            processor-control I/O port is not admitted, and a CPU without
            MONITOR and MWAIT gets no port at all, so it has no idle entry
            from this package. §26.1 does not exempt such a CPU; §5.1's x64
            row does not require MONITOR and MWAIT.
            (Closed in the package at 6440, PW-095 and PW-096; last entry of
            this section.)
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "29586-29592")

        DocMarkdown(#"""
        The four decisions are in `tarwin-power/decisions.md` and not in
            `docs/decisions.md` (§1.4 rule 1; section 38).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "29593-29594")

        DocMarkdown(#"""
        **Section re-read at 6370** (last at 2719), clause by clause, caller
          by caller; read, tests not run. Every operation named below was
          searched for outside `tarwin-power` and outside tests and benchmarks.
          No gap of the entries above is closed; the status stays Mechanism.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "29595-29598")

        DocMarkdown(#"""
        **What changed since 2719.** `tarwin-power/Sources/TarwinPower` is
            in the linked kernel's module list
            (`tessera/build/tarwin-kernel/build-kernel.sh:153`), so the module
            is compiled for the kernel profile and linked. No source of the
            composition (`tessera/build/tarwin-kernel/Sources/TarwinKernel`)
            imports it: the kernel that boots names no type of this section.
            `TarwinPowerPorts`, `TarwinPowerKernel` and `TarwinPowerPolicy`
            are named outside the package only by the host-suite registry
            (`conformance/Sources/HostSuites/Registry.swift`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "29599-29607")

        DocMarkdown(#"""
        §26.1 ("Suspend-to-idle … CPUs in their deepest idle state,
            devices in low-power states, memory in self-refresh, wake on
            configured interrupts"). `SuspendPlatform` has two kinds of
            conformer: the conformance guest
            (`conformance/guest/Sources/GuestCases/Power.swift`,
            `PowerWake.swift`) and the hosted machine
            (`tarwin-arch-hosted/.../Suspend.swift`). `planSuspend`,
            `KernelPowerSpace`, `KernelPowerContext` and `PowerCallMachine`
            have no caller outside the package. **Gap, new observation:** no
            source issues PSCI `SYSTEM_SUSPEND` (only the function identifiers
            are declared,
            `tarwin-arch-aarch64/Sources/TarwinArchAarch64/PSCIStart.swift:39`–`:40`),
            no x64 source enters S0ix or programs a platform's low-power idle,
            and memory self-refresh exists only in the hosted machine and as
            `prepareMemorySelfRefresh` of the conformance guest. "Connected
            standby … on mobile devices": `connectedStandbySupported` has no
            reader outside the package. "Tarwin does not hibernate": no source
            writes memory to storage for a power state; conformant by absence.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "29608-29625")

        DocMarkdown(#"""
        §26.2 ("interrupts from devices DeviceKit marks wake-capable,
            timers flagged as wake sources, and network packets matching
            registered wake patterns"). Timers: the kernel timer space carries
            the flag and the entitlement (`wakeEntitled`,
            `tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelRingObjects.swift:146`;
            `systemSlept(for:)`, `KernelTimerSpace.swift:303`), and neither has
            a caller in a kernel composition (section 17). Devices: the USB
            host driver suspends its controller with a wake policy
            (`drivers/usb/Sources/UsbHostDriver/Driver.swift:385`,
            `drivers/usb/Sources/UsbHost/Power.swift:272`), which is the one
            driver-side wake arming under `drivers/`. **Gap, new observation:**
            `registerPattern` and `WakePattern` are named outside the package
            only by the conformance guest (`GuestCases/PowerWake.swift`); no
            source of `drivers/usb-net`, `drivers/virtio`, `tarwin-net` or
            `tarwin-device` carries a wake pattern to a network device, so
            "network packets matching registered wake patterns" stops at the
            registry. `WakeLock` ("each is attributed to its process, and the
            power service sees who holds what"): `forEachHolder` and
            `activate(id:` are called outside the package only by the
            conformance guest; no power service exists to see them
            (`grantRingPolling` is still only defined, in
            `tarwin-ipc/Sources/TarwinIPCObservers/RingPolling.swift`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "29626-29647")

        DocMarkdown(#"""
        §26.3 ("the kernel asks DeviceKit to suspend devices in dependency
            order and resumes them in reverse order"). `SystemShutdown`,
            `DeviceManagerLink` and `DevicePowerPlane` have one new user
            outside the package and the conformance guest:
            `tarwin-update/Sources/TarwinUpdateDevices/DeviceQuiesce.swift`
            (the soft reboot's quiesce, section 29). The suspend path itself
            is still driven only by the conformance guest and the hosted
            machine.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "29648-29655")

        DocMarkdown(#"""
        §26.4 rule 1 ("Thermal zones come from firmware tables and from
            sensor drivers. The kernel's thermal policy caps cluster
            frequencies, then restricts `Background` and `Utility` work, then
            caps `UserInitiated`"). `acpiThermalZones`,
            `acpiThermalTemperature` and `deviceTreeThermalZones` have no
            caller outside the package. A driver of the Thermal family now
            exists, `drivers/acpi-thermal` (section 19), which supersedes "no
            driver of that family under `drivers/`" above; it imports nothing
            of `TarwinPower`, and no path carries a zone reading from a driver
            host to the kernel's registry. **Gap, narrowed:** the first
            step of the order has an actuator that no composition builds.
            `SchedulerFrequencyHardware`
            (`tarwin-sched/Sources/TarwinSched/FrequencyControl.swift:12`) now
            has a target conformer, `ClusterFrequencyActuator`
            (`tarwin-power/Sources/TarwinPower/FrequencyActuator.swift`), over
            `X64PerformancePort` and `RvPerformancePort`
            (`tarwin-power/power-ports/Sources/TarwinPowerPorts/Performance.swift`)
            and `MappedPerformancePort`
            (`tarwin-power/Sources/TarwinPower/PerformanceRegister.swift`;
            decisions PW-097 to PW-100). It has no caller outside the package,
            neither port has written a register on a machine, and registers in
            a platform communication channel, `_PCT` I/O ports and SCMI message
            transports are not driven. `acpiPerformanceStates`,
            `acpiPerformanceLimit` and `deviceTreeOperatingPoints` have no
            caller outside the package. `ClusterGovernor` is used outside it
            by the conformance guest and by
            `tarwin-sched/hosted/Sources/TarwinSchedHosted/ThermalFrequency.swift`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "29656-29682")

        DocMarkdown(#"""
        §26.4 rule 2 ("Processes see the thermal state (`Nominal`, `Fair`,
            `Serious`, `Critical`) through LibTessera"). The four names agree:
            `ThermalLevel` (`tarwin-power/Sources/TarwinPower/Thermal.swift:2`–`:5`)
            and LibTessera's reader, which accepts `thermalLevel <= 3`
            (`libtessera/Sources/LibTesseraNative/Power.swift:9`, `:33`). The
            `PowerPage` it reads is written outside the package by the
            conformance guest and by `drivers/mac-power`; no kernel
            composition maps it into a process.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "29683-29690")

        DocMarkdown(#"""
        §26.4 rule 3 ("Skin-temperature targets apply to handheld
            devices, including when they are docked and driving a display").
            `handheld` and the chassis kind are named outside the package only
            by the conformance guest (`GuestCases/PowerThermal.swift`); no
            firmware decoder or DeviceKit source sets a machine's chassis.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "29691-29695")

        DocMarkdown(#"""
        §26.5 ("CPU energy from the energy model and its run time per
            frequency, plus GPU, display and radio energy reported by
            drivers. The power service exposes it"). `switchCPU`,
            `bindCounter`, `sampleActiveAccounts`, `CPUEnergyModelSet` and
            `EnergySource` have no caller outside the package: the scheduler's
            context switch does not account run time per frequency, no driver
            reports a component's energy, and there is no power service.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "29696-29702")

        DocMarkdown(#"""
        Decisions. `tarwin-power/decisions.md` has 100 rows (PW-001 to
            PW-100) and `docs/decisions.md` has all of them (§1.4 rule 1;
            section 38).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "29703-29705")

        DocMarkdown(#"""
        Folded at 6511 (PW-095 and PW-096, the change of 6440; read,
          `tests/HaltIdleProbe/run.sh` run here on QEMU 6.2: "passed emulated
          and under hardware virtualization"; the package's host tests not
          run), §26.1. The x64 gap of the entry folded at 5609 is closed in
          the package:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "29706-29710")

        DocMarkdown(#"""
        A CPU without usable MONITOR and MWAIT has `X64HaltIdlePort`
            (`tarwin-power/power-ports/Sources/TarwinPowerPorts/X64.swift:278`):
            its architectural wait is `sti; hlt; cli` in the package's own
            assembly (`Sources/TarwinPowerPortsX64Asm/Idle.S`), and its wake is
            `X64IdleInterruptWake` (`X64.swift:101`; `x64InterruptWait`,
            `:164`), two atomic words with which a waker sends an interrupt
            only to a CPU that marked itself waiting (PW-095).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "29711-29717")

        DocMarkdown(#"""
        Both x64 ports admit a `_CST` state entered by a processor-control
            port read when the board gives them an `X64PortReadIdle`
            (`:81`; `x64IdleAdmits` `:32`, `x64HaltIdleAdmits` `:48`); port
            zero is never admitted, and a board is to make the value only for
            a processor that needs neither bus-master arbitration turned off
            nor a cache flush in those states (PW-096).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "29718-29723")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside `tarwin-power` constructs
            `X64HaltIdlePort`, `X64PortReadIdle` or `X64IdleInterruptWake`
            (searched in `tarwin-arch-x64`, `tarwin-sched`, the conformance
            guest and `tessera/build/tarwin-kernel`), and
            `build-kernel.sh` still lists `tarwin-power/Sources/TarwinPower`
            (`:153`) and not `TarwinPowerPorts`: the first gap of the 5609
            entry is unchanged, and the linked x64 kernel's idle thread still
            waits with `tarwin-arch-x64`'s own halt. A `_CST` C3 that needs
            `ARB_DIS` or a cache flush stays withdrawn on every board (PW-096
            says why: an `IdleEntry` carries a port and no C type). The probe
            is not in the host-suite registry (section 34).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "29724-29734")

        DocMarkdown(#"""
        Decisions. `tarwin-power/decisions.md` now has 96 rows (PW-001 to
            PW-096); PW-049 to PW-096 are only in the package file.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "29735-29736")

        DocMarkdown(#"""
        Folded at 7069 (AX-056, the change of 6763; read, the probe not run
          here), §12.7 rule 2 ("The idle governor chooses CPU idle states")
          and §26.1, with §18.4 and §25.8. `tarwin-arch-x64` now has the two
          x64 idle entries that need no wake word, beside the MONITOR and
          MWAIT of AX-053:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "29738-29742")

        DocMarkdown(#"""
        `x64HaltWait(clearBuffers:)`
            (`tarwin-arch-x64/Sources/TarwinArchX64/IdleWait.swift:70`): STI
            directly before HLT, CLI after, so an interrupt pending at the
            call ends the halt; `x64PortWait(_:clearBuffers:)` (`:90`) enters
            an ACPI state by a byte read of its system I/O port
            (`X64PortIdleState`, `:12`) with interrupts masked. Both are
            refused with interrupts unmasked, and `clearBuffers` executes VERW
            last (§25.8). System I/O ports are `x64PortRead8/16/32` and
            `x64PortWrite8/16/32` (`PortIO.swift:27` to `:62`;
            `x64PortAccessValid`, `:73`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "29743-29752")

        DocMarkdown(#"""
        Two changes to the exception path, which bear on §18.4
            ("Exception entry saves the interrupted context ... and
            dispatches"): a trap delivered exactly on the HLT or MWAIT of a
            wait resumes past it, and a return to a kernel address other than
            the interrupted one rewrites the supervisor shadow stack's copy
            with WRSS. AX-056 states what was executed nowhere: a port read
            that stops a CPU, and the shadow-stack rewrite (no emulator here
            has CET shadow stacks); `tests/check-entry-assembly.sh` checks
            only that the instructions are in the exit.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "29753-29761")

        DocMarkdown(#"""
        The probe is registered: `probe.x64.idle-wait`, suite `power`
            (`conformance/Sources/HostSuites/Registry.swift:1081`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "29762-29763")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside `tarwin-arch-x64` names
            `x64HaltWait`, `x64PortWait`, `X64PortIdleState` or the port
            accessors (searched in every package's sources, the conformance
            guest and `tessera/build/tarwin-kernel`). So there are now two
            implementations of the same x64 idle, this one and
            `tarwin-power/power-ports`' `X64HaltIdlePort` and
            `X64PortReadIdle` of PW-095 and PW-096 (the entry folded at 6511
            above), each with its own assembly, and neither is called by a
            governor or by the linked kernel; `build-kernel.sh` lists
            `tarwin-power/Sources/TarwinPower` and not `TarwinPowerPorts`.
            Which of the two the x64 idle thread uses is for their owners to
            decide before one is linked; §12.7 and §26.1 name no entry
            mechanism, so the specification is not what decides it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "29764-29776")

        DocMarkdown(#"""
        Folded at 7266 (PW-101 to PW-104, the change of 7088; read,
          `EnergyRunBookTests` and `EnergyAccountingMachineTests` run here: 9
          tests passed), §26.5 ("CPU energy from the energy model and its run
          time per frequency") with §12.5. The package now has the form the
          dispatch path of a kernel with more than one CPU can use:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "29778-29782")

        DocMarkdown(#"""
        `EnergyRunBook`
            (`tarwin-power/Sources/TarwinPower/EnergyRunBook.swift:23`): one
            cache-line slot a CPU and one cell a process, added to atomically
            at each boundary (`switchCPU` `:99`, `frequencyChanged` `:150`,
            `settle` `:166`), so a switch takes no lock shared with another
            CPU (PW-101). A ledger made over a book
            (`EnergyLedger.swift:133`) moves a cell into its account when the
            account is sampled or closed; a sample holds what each CPU added
            up to its last boundary (PW-102), and a close while a CPU runs
            for the account is refused (PW-103).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "29783-29792")

        DocMarkdown(#"""
        `EnergyAccountingMachine`
            (`EnergyAccountingMachine.swift:35`) wraps a CPU's
            `SchedulerMachine` and makes the scheduler's accounting hooks the
            boundaries (`endCPUAccounting` `:84`, `beginCPUAccounting` `:93`),
            charging the process of the *charging* thread, which is §12.5's
            donated service billed to the caller (PW-104); its inputs are an
            `EnergyDispatchBinding` (`:4`: the clock, a thread's account, the
            CPU's frequency).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "29793-29800")

        DocMarkdown(#"""
        `check-energy-profile.sh:23` compiles `EnergyRunBook.swift` in
            the kernel profile for the three targets (not run here).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "29801-29802")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside `tarwin-power` and its
            tests names `EnergyRunBook`, `EnergyAccountingMachine` or
            `EnergyDispatchBinding` (searched in every package's sources, the
            conformance guest and `tessera/build/tarwin-kernel`): no
            composition wraps a scheduler machine, so the §26.5 gap of the
            entry above ("the scheduler's context switch does not account run
            time per frequency") is narrowed to its caller. No conformer of
            the binding exists outside the tests, no driver reports a
            component's energy, and there is no power service. The serialized
            `EnergyLedger.switchCPU` is called outside the package only by
            `conformance/tests/PowerConformanceTests/Power.swift`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "29803-29813")

        DocMarkdown(#"""
        Decisions. `tarwin-power/decisions.md` has 104 rows (PW-001 to
            PW-104) and `docs/decisions.md` has all of them.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "29814-29815")

        DocMarkdown(#"""
        Folded at 8116 (AH-062, the change of 8109; read, tests run). §12.7
          item 1 ("Frequency is chosen per cluster by the scheduler ... and
          capped by thermal policy (section 26.4)") and §26.4 rule 1 ("The
          kernel's thermal policy caps cluster frequencies") have, on the hosted
          machine, the registers a kernel writes:
          `HostedMachine.installPerformanceControls`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PerformanceRequests.swift:173`)
          gives clusters request registers under one of the two coordinations
          of `tarwin-power`'s `FrequencyCoordination`, and
          `HostedPerformanceRequestHardware` (`:335`) is the hardware side a
          kernel is given; `setPerformanceRequestsRefused` (`:302`) is the
          test's fault. Tests `PerformanceRequestTests.swift` and a benchmark in
          `Benchmarks.swift`, run here (see the header).
          **Gap that stands:** this is the test machine's half. Nothing outside
          `tarwin-arch-hosted` calls `installPerformanceControls`: no scheduler
          or thermal policy of a linked kernel writes a request through it, and
          no bare-metal architecture package writes a real performance register
          from the scheduler's choice.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "29817-29834")

        DocMarkdown(#"""
        Folded at 9032 (PW-105 to PW-107, the change of 8887; read), §26.2
          ("network packets matching registered wake patterns"). The gap
          recorded above was that nothing hands a received packet to the
          match. The kernel side now exists: `WakeSourceRegistry.matchPacket`
          (`tarwin-power/Sources/TarwinPower/WakeSources.swift:556`, `:574`)
          reads only the chain of the receiving device's armed patterns,
          newest first, and only patterns armed for the sleep whose token is
          given match; `PacketWakeWatch`
          (`Sources/TarwinPower/PacketWake.swift:13`) is the per-device
          switch, one atomic word that is zero while the machine runs, so a
          packet costs one load outside a sleep, and `received` (`:54`)
          signals the `WakeGate` with cause `networkPattern` without consuming
          the packet. `WakePattern.matches(count:byteAt:)` (`:81`) matches a
          packet in place in a ring or a buffer chain.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "29836-29849")

        DocMarkdown(#"""
        PW-107 changes the Power suite's cycle runner: a cycle whose own
            self-wake came due before admission is planned again (bounded)
            and counted as `replanned`, since the refusal was correct (§26.2)
            and the cycle never suspended. The 10,000 cycles of §34.1 are
            still 10,000 suspensions; a replanned one is neither counted nor
            failed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "29850-29855")

        DocMarkdown(#"""
        Not in the specification, chosen by PW-105: who matches. A device
            that matches in hardware raises its wake interrupt; for one that
            cannot, the kernel matches on its receive path. §26.2 names the
            source and not the matcher; no text was changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "29856-29859")

        DocMarkdown(#"""
        **Gap that stands.** No source outside `tarwin-power` and the
            conformance guest names `matchPacket` or `PacketWakeWatch`
            (searched every package and `tessera/build`): no network driver
            and no receive path of `tarwin-net` opens a watch or hands it a
            packet, so the earlier sentence "no network driver ... hands a
            received packet" still holds with the new entry points in place
            of `activate(id:rawPacket:)`. It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "29860-29866")

        DocMarkdown(#"""
        Folded at 9598 (AH-070, the change of 9531; read,
          `IdleEntryTests` run), §26.1 with §12.7 and §5.2. The hosted machine has a firmware idle entry:
          `HostedIdleEntryPort`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/IdleEntry.swift:247`)
          over `idleEntry(cpu:index:)` (`:116`), `admitsIdleEntry` (`:141`)
          and `enterIdle(by:)` (`:163`), with firmware that can be told to
          reject or deny a state (`:208`, `:228`) and a count of the calls
          made (`:237`). It is named only by that file, its tests
          (`IdleEntryTests`, nine) and the package's benchmarks: no kernel
          composition and no power suite enters idle through it. Host
          evidence of the hosted HAL only; the status stays Mechanism.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "29867-29877")

        DocMarkdown(#"""
        Read at 9598 (the change of 9491; not run): the Power suite's
          cycle runner as PW-107 describes it (the entry of 9032 above) is
          what `tarwin-power/Sources/TarwinPower/SuspendCycleSuite.swift` and
          `conformance/guest/Sources/GuestCases/Power.swift:225` hold; the
          change adds no decision row and no finding.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "29878-29882")

        DocMarkdown(#"""
        Folded at 10423 (PW-108, the change of 10412; read and run). §26.2:
          "Wake sources are registered by drivers and gated by policy". PW-105
          and PW-106 left the receive path that feeds a device's
          `PacketWakeWatch` unnamed; the nested package `tarwin-power/net-wake`
          names it: `NetWorker.beginPacketWake(sleep:watch:gate:kick:match:
          woke:)` attaches the watch at the worker's ingress packet-filter site
          and opens it, `endPacketWake` closes it and detaches
          (`tarwin-power/net-wake/Sources/TarwinPowerNetWake/PacketWakeTap.swift:
          46`, `:76`). The tap always passes the packet, sits behind the
          interface's own filters and exists only for the length of a sleep.
          Caller by caller: nothing outside the package's own test calls either
          function (the sleep path that PW-108 says calls them is not written),
          and no composition under `tessera/build` names the package. The
          finding of 9032 (who matches) therefore moves one step: the mechanism
          reaches the network worker, not yet a sleep. The status stays
          Mechanism.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "29883-29898")

        DocMarkdown(#"""
        Folded at 11326 (PW-109 to PW-111, the change of 11297; read; test
          result in the header), §26.2 and §26.4 with §9.4. The operations the
          power service makes with its `Power` resource now have train-private
          numbers and a native provider:
          `PowerServiceCalls` and `KernelPowerServiceContext`
          (`tarwin-power/power-kernel/Sources/TarwinPowerKernel/PowerServiceCalls.swift`).
          `Power.wakeLocks` writes a bounded page of PW-109's oldest-first holder
          view (112-byte version-1 records, at most 16, built in kernel scratch
          and copied out after the power lock is released) and
          `Power.revokeWakeLock` revokes the lock a record names. Bank
          `0x10910` carries `Power.registerThermalZone`, `recordThermalSample`,
          `removeThermalZone` and `thermalState` over `KernelThermalSpace`
          (`KernelThermalSpace.swift`): zones are owned by the registering
          process, samples are stamped by the kernel's Boot clock, a dead
          owner's zones are dropped, and the service reads the same evaluation
          the governors were given rather than a fresh walk. The resource handle
          is checked as the registered `Power` resource with `Inspect`.
          **Gaps:** no kernel composition constructs the thermal space or
          registers this provider, no `PowerCallMachine` outside tests backs
          the context, no user-space power service calls it, no driver of the
          `Thermal` family reports zones through it, and the conformance
          registry only names the new numbers (`conformance/Sources/Acceptance/SyscallCalls.swift:209`
          to `:214`). Sleep, shutdown, frequency ceilings, polling CPUs, wake
          sources and energy accounts remain unnumbered. Status unchanged.
          **Decision-record finding:** the central rows PW-110 and PW-111 say
          the banks are `0x10600` and `0x10610`, but `extensions.txt:93` and
          `:98`, the generated call numbers and the implementation use
          `0x10900` and `0x10910` (`0x10600` is the Launch bank). The rows are
          their writer's to correct; the implemented numbers are the latter.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "29900-29928")

        DocMarkdown(#"""
        Folded at 11326 (AH-076, the change of 11275; read, tests not run),
          §26.1's bounded suspend transition with §29.3's handoff scan. The
          hosted machine now keeps online CPUs in eight seq-cst bitmap words
          (`HostedOnlineCPUSet`,
          `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Machine.swift:262`);
          `enter` inserts the bit before publishing the per-CPU online flag and
          checking the self-refresh and kernel-handoff flags (`:558` to `:581`),
          `leave` clears the per-CPU online state and flag and then removes the
          bit (`:615` to `:634`), and the suspend, memory-self-refresh and
          soft-reboot paths scan only the
          bitmap before confirming each selected CPU under its monitor
          (`Suspend.swift:194`, `:359`; `SoftReboot.swift:137`). The publication
          protocol is the same as the scan it replaces, while an offline CPU no
          longer costs a cache miss. **Limit of evidence:** eight words are the
          hosted machine's own `maximumCPUCount` of 512 (`Machine.swift:339`),
          so the flat-cost evidence does not reach §32's kernel limit of 4,096
          CPUs; and this remains the hosted model, not a target suspend or soft
          reboot. No status changes.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "29930-29947")

        DocMarkdown(#"""
        Folded at 11421 (TS-148, the change of 11404; read, tests not run),
          §26.4 rule 1. `Default` work now shares the `UserInitiated` CPU-time cap
          when the power composer supplies one, the least restrictive reading that
          does not invert §12.1's class order. The scheduler-side throttle remains
          mechanism in `tarwin-sched`; no power composer, thermal poll or linked
          kernel supplies the cap. This does not answer the specification's silence:
          open question 18 records the choice. The wake-lock, thermal-call and
          composition gaps of this section stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "29949-29956")

        DocMarkdown(#"""
        Folded at 12609 (PD-122, the change of 12591; read, `TimeAlarmTests`
          not run), §26.1/§26.2 wake-source evidence. An ACPI Time and Alarm
          driver now publishes the defined `_GCP` bits as
          `acpi.timeAlarmCapabilities`, preserving expiration-status validity and
          each timer's S4/S5 reach on AC or DC while masking reserved bits; the
          generic `power.wakeCapable` boolean remains separate
          (`drivers/rtc/Sources/RealTimeClockDriver/ACPITimeAlarm.swift` and
          `Driver.swift`). Together with PD-121 this gives the power service
          machine-declared reach instead of a mere wake boolean. **Gaps:** the
          fact is driver-publication evidence only; no power service consumes it
          in a booted composition, no sleep is armed or observed on target, and
          the power/thermal composition gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "29958-29969")

        DocMarkdown(#"""
        Folded at 12654 (the change of 12654; read, tests not run), §26 wake
          fact validation. The RTC driver's ACPI Time and Alarm interpreter now
          validates the complete time record rather than trusting partial
          firmware-shaped fields, with `TimeAlarmTests` covering the added
          refusals. This strengthens the input side of the PD-122 capability
          publication recorded at 12609. **Gaps:** still no power-service
          consumer, armed sleep or target wake evidence; driver tests were not
          run here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "29971-29978")

        DocMarkdown(#"""
        Folded at 13136 (PW-117, the change of 13136; read, tests not run),
          the first wire path for §26.1–3's suspend-to-idle and connected-standby
          transitions. `Power.sleep(power, mode)` is decoded in
          `tarwin-power/power-kernel/Sources/TarwinPowerKernel/PowerServiceCalls.swift:135`
          to `:136` and `:459` to `:461`, with the mode numbering at `:232` to
          `:241`; `KernelPowerPolicySpace.sleep`
          (`KernelPowerPolicySpace.swift:129` to `:172`) serializes admission and
          the deep-idle cycle through the composition's pinned `SystemSleep`
          controller and machine hooks for wake sources, device dependency order,
          CPU parking, memory self-refresh and timer evidence. The synchronous
          first-word outcome distinguishes wake interrupt, wake timer, network
          packet, policy wake, arming failure, device refusal, platform refusal,
          missing wake evidence and an unfinished rollback. **Gaps:** at 13194 the
          only conformer of the machine hooks is the package test host (searched
          `withPowerSleepController`/`powerSleepArmWakeSources`); the default
          machine fails closed with nothing armed, no linked kernel or target
          platform enters either sleep state, and no real drain/wake measurement
          exists. PW-117 is a package-only decision row at 13194 and its row has
          four cells rather than Appendix B's three (section 38). Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "29980-29998")

        DocMarkdown(#"""
        Folded at 13285 (LT-057, the change of 13285; read, tests not run) and
          13294 (PW-118, the change of 13294; read, tests not run), §26.1–3. The
          power service now has a thin typed user-side `powerSleep(_:mode:)`
          (`libtessera/Sources/LibTesseraNative/PowerService.swift:512` to `:527`)
          whose outcome enum carries the kernel's four wake causes, three refusals,
          platform-returned evidence and recovering state; its test drives both
          modes through the production decoder on all three argument-passing ports
          (`PowerServiceKernelTests.swift:338` to `:360`). Inside the kernel,
          `KernelWakeSourceSpace.armForSleep` and `disarmForSleep`
          (`tarwin-power/power-kernel/Sources/TarwinPowerKernel/KernelWakeSourceSpace.swift:98`
          to `:126`) now supply the pinned rollback scratch and invoke the board's
          per-source callbacks under the wake-source lock, with the lock order
          PW-118 states. This connects the registry mechanism to the shape of the
          sleep path. **Gaps:** searched at 13327, the only composition that wires
          those callbacks is the package test host; the default machine hooks still
          fail closed, no production board implementation arms a real interrupt,
          timer or network pattern, no power-service process consumes
          `powerSleep`, and no linked kernel or target enters either state. PW-118
          is a package-only decision row (section 38). Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "30000-30018")

        DocMarkdown(#"""
        Folded at 15123 (PW-125, the change of 14616; read, tests not run),
          §26.1's transition to Off and the shutdown path the new TW-054 text
          now states. `KernelPowerPolicySpace.shutdown` invokes the machine
          requirement `powerShutdownAccepted` only for `.finished(.accepted)`,
          after platform acceptance and while the power-policy lock is still
          held (`tarwin-power/power-kernel/Sources/TarwinPowerKernel/KernelPowerPolicySpace.swift:235`
          to `:249`); refusals and unfinished rollbacks produce no Off record.
          The composition records `SystemPowerStateMachine.powerOff`, including
          a shutdown accepted from connected standby's maintenance phase, and
          the transition is terminal to later shutdown calls
          (`power-kernel/Tests/TarwinPowerKernelTests/PowerShutdownCallTests.swift:1`
          to `:187`). Device quiesce remains dependent-before-provider and
          rollback reverse-order. **Gaps:** the only machine behind the hook is
          the package test host; no production power service, board power plane
          or linked kernel performs the transition. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "79")
            .docAttribute("audit-node-source-lines", "30020-30034")

    }
}
