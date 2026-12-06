import DocKit

/// Specification audit for §4, Architecture. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 11825–12040.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§4 Architecture — Mechanism", path: "tarwin/spec-audit/foundation/04-architecture")
enum SpecAudit04Architecture {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 11825–12040. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "11825-12040")
            .docAttribute("audit-source-sha256", "571a41ab4bdbae0162459a3dbb48da8344019abe5738022d7806da67774cc510")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16164; read, not run), §4.2. `TarwinBoot`
          gains a Command Response Buffer transport for the platform TPM: locality
          zero only, validated command/response windows, ordered copies through the
          device-published memory, exactly one start and terminal failure for bounded
          polling, malformed replies, device errors or locality-release failure
          (BO-102). This is a host-tested transport mechanism; no physical CRB,
          production measured-boot chain or attestation acceptance is claimed. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "11827-11834")

        DocMarkdown(#"""
        §4.2 (what is in the kernel): each listed subsystem has a package.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "11836-11836")

        DocMarkdown(#"""
        §4.3 rule 2 (authority as handles to resources): the ten resource kinds are
          in `tarwin-object/Sources/TarwinObject/Resource.swift:4`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "11837-11838")

        DocMarkdown(#"""
        Composition: `tessera/build/tarwin-kernel` links the kernel packages into
          one image per architecture and runs the bootstrap only (see Overall 1).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "11839-11840")

        DocMarkdown(#"""
        Gap: after the bootstrap only the page allocator is started (since
          2604, §14), so the kernel of §4.1 does not yet schedule, serve a heap
          allocation or serve a system call; the user-space
          services of §4.1 (`tessera.init`, Launcher, Namespace, Presence, the compile
          service) do not exist as Tarwin processes.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "11841-11845")

        DocMarkdown(#"""
        §4.2 ("Every device driver" in user space): fifteen driver packages under
          `drivers/` (NVMe, UFS, USB host and storage, virtio, input, RTC, platform,
          the paravirtual and Adreno GPUs, and the hosted Mac drivers of
          TarwinHosted.md). They depend on the wire and DeviceKit modules
          (`TarwinDeviceKit`, `TarwinIPC`, `TarwinBlockWire`, `TarwinNetWire`).
          **Gap** (verified at 2604; "to verify" until then):
          `drivers/adreno-gpu/Sources/AdrenoGPU/{Discovery,Platform,Provider}.swift`
          import the kernel module `TarwinDevice` itself
          (`drivers/adreno-gpu/Package.swift:10`) and take the kernel registry's
          `HardwareDevice` record as their input (`Discovery.swift:17`, `:71`). A
          driver is a user-space process (§4.2) that reaches its device "through
          handles" (§4.3 rule 1); it cannot link a kernel module or be passed a
          kernel record. The driver's README says no platform profile admits a
          device yet, so the code does not run on hardware; the interface it is
          written against is the wrong side of the boundary. The other fifteen
          driver packages' sources do not import it (the virtio package's
          `BlockQTest` tool does, as a host test harness).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "11846-11862")

        DocMarkdown(#"""
        Re-read at 2557, the boot-critical drivers of §4.2 one by one. Present
          as sources: GICv3 with ITS
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/GICv3.swift`,
          `GICv3ITS.swift`) and GICv4 (`tarwin-hv/Sources/TarwinHV/GICv4.swift`);
          x2APIC and IOAPIC
          (`tarwin-arch-x64/Sources/TarwinArchX64/InterruptControllers.swift`); AIA
          (`tarwin-arch-rv64/Sources/TarwinArchRv64/AIA.swift`); SMMUv3, AMD-Vi and
          the RISC-V IOMMU (`tarwin-device/Sources/TarwinDevice/Smmuv3.swift`,
          `AmdVi.swift`, `RiscvIommu.swift`) and VT-d
          (`tarwin-arch-x64/Sources/TarwinArchX64/VtdTables.swift`); the TPM's TIS
          interface (`tarwin-boot/Sources/TarwinBoot/TPMFIFO.swift:17`); a watchdog
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/GenericWatchdog.swift`);
          the device tree (`tarwin-boot/Sources/TarwinBoot/DeviceTree.swift`).
          `drivers/` holds sixteen packages at 2557.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "11863-11876")

        DocMarkdown(#"""
        **Gap, §4.2 ("the TPM 2.0 interfaces (CRB, TIS, firmware TPMs)"):** TIS
          only. No source of `tarwin-boot`, `tarboot`, `tarwin-security` or
          `tarwin-device` implements the command-response-buffer interface, which
          is the one x64 firmware TPMs present, nor a firmware TPM reached through
          a secure-world call. `TPMFIFO` runs over `TPMFIFORegisters`
          (`TPMFIFO.swift:5`); it is used by `tarboot`'s SoC entry
          (`tarboot/soc/aarch64/Main.swift`), a driver test tool and tests.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "11877-11883")

        DocMarkdown(#"""
        **Gap, §4.2 ("the SoC secure element's mailbox"):** the code that needs
          a secure element states it as a protocol or an opaque reference
          (`tarwin-panic/Sources/TarwinPanic/Recovery.swift:47`,
          `tarwin-security/Sources/TarwinSecurity/VolumeKeys.swift:155`); there is
          no mailbox driver behind either. (BO-080 adds the driver,
          `tarwin-boot/Sources/TarwinBoot/SecureElement.swift`, and `tarboot`'s
          raw payload uses it; these two are not bound to it.)
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "11884-11890")

        DocMarkdown(#"""
        **Gap, §4.2 ("UEFI runtime services"):** no kernel package calls a
          runtime service (variables, time, reset, capsule); the UEFI code is
          `tarboot`'s use of boot services before the handoff.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "11891-11893")

        DocMarkdown(#"""
        Re-read at 5495, clause by clause (last at 2557).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "11895-11895")

        DocMarkdown(#"""
        §4.1 and the left column of §4.2, row by row. Each kernel subsystem
            is a package under `tessera-packages/tarwin/`: objects, handles and
            rights `tarwin-object`, IPC `tarwin-ipc`, the system-call layer
            `tarwin-syscall`; scheduler `tarwin-sched`, virtual memory with
            the pagers, the compressor (`tarwin-mm/Sources/TarwinMM/Compressed.swift`,
            `CompressedSegment.swift`) and the kernel allocator `tarwin-mm`,
            time `tarwin-time`; image loader `tarwin-loader`, code signing and
            entitlement checks `tarwin-security`; TRFS `trfs`, the block layer
            `tarwin-block`; the network stack and packet filtering `tarwin-net`
            (`Sources/TarwinNet/PacketFilter.swift`); device access
            `tarwin-device`; GPU memory objects and fences `tarwin-gpu`; the
            hypervisor `tarwin-hv`; probes `tarwin-probe`, tracing
            `tarwin-trace`, power and thermal `tarwin-power`. The module list
            the kernel image is built from
            (`tessera/build/tarwin-kernel/build-kernel.sh:140` to `:150`)
            names `TarwinDevice` and not `TarwinDeviceKit`, so the manager's
            side of DeviceKit is not linked into the kernel, as the right
            column requires.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "11896-11913")

        DocMarkdown(#"""
        **The gap bullet above ("after the bootstrap only the page
            allocator is started") is superseded.** By its README
            (`tessera/build/tarwin-kernel/README.md:58` to `:67`) the linked
            kernel reaches a scheduler stage on aarch64 and rv64: the boot
            processor's clock, local timer and a run queue, with the bootstrap
            continuing on a kernel thread. **Gap that stands (§4.1):** the
            same README (`:92` to `:95`) says the kernel heap, secondary
            processors and the launch of `tessera.init` are not wired and the
            run queue is the single-processor bootstrap queue, and `TarwinNet`
            is still left out of a full build (`:88` to `:91`). So of the
            kernel box of §4.1 a linked kernel runs the page allocator, one
            processor's scheduling and time; no system call is served, and no
            user-space box of the diagram runs on it. (Read from the README;
            the image was not rebuilt in this round.)
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "11914-11927")

        DocMarkdown(#"""
        §4.2, right column, "Every device driver: storage controllers,
            network interfaces, GPUs, NPUs, display, audio, input, USB, Wi-Fi,
            Bluetooth, cellular, sensors, cameras". `drivers/` holds 26
            packages at 5495: storage `nvme`, `ufs`, `usb-storage`, `virtio`;
            network `usb-net`, `virtio`; GPUs `tvgpu`, `adreno-gpu`,
            `metal-gpu`; input `input`, `ps2`, `i2c-hid`, `mac-hid`; USB
            `usb`; sensors `hid-sensors`; and the platform ones (`platform`,
            `gpio`, `pinctrl`, `i2c-designware`, `scmi`, `rtc`, `acpi-ec`,
            `acpi-power`, `acpi-thermal`). Display and audio exist only as the
            hosted Mac drivers (`mac-display`, `mac-audio`) and the
            paravirtual GPU's scanout. **Gap:** no driver source names Wi-Fi,
            cellular, a camera or an NPU, and Bluetooth is named only by
            `drivers/input` (searched, ignoring letter case, in the sources of
            `drivers/`, tests excluded). The rule §4.2 states is where such
            code lives, and no kernel package holds any of it, so nothing is
            on the wrong side; the classes are simply unwritten.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "11928-11943")

        DocMarkdown(#"""
        §4.2 ("Every device driver" in user space) and §4.3 rule 1 ("A
            driver can only reach the device it was given, through handles"),
            the imports of every driver source read again. The gap recorded
            above for `drivers/adreno-gpu` stands unchanged
            (`Sources/AdrenoGPU/Discovery.swift`, `Platform.swift` and
            `Provider.swift` import `TarwinDevice`). Three hosted drivers also
            import kernel modules: `drivers/metal-gpu`
            (`Sources/HostedMetalGPU/Resources.swift:4` to `:6`: `TarwinGPU`,
            `TarwinObject`, `TarwinSyscall`), `drivers/mac-display`
            (`Sources/MacDisplayDemo/Demo.swift`: `TarwinGPU`) and
            `drivers/mac-power` (`Sources/MacPowerDriver/Driver.swift:3`:
            `TarwinPower`, whose `PowerPageWriter` it uses to write the power
            page itself). They are macOS processes of the hosted kernel
            (TarwinHosted.md), where kernel and driver are both host code, so
            this is recorded as a boundary to watch and not as a gap of §4.2:
            a driver of a target kernel written the same way would link
            kernel code. The other driver packages' sources import the wire
            and DeviceKit modules only (`TarwinDeviceKit`, `TarwinIPC`,
            `TarwinBlockWire`, `TarwinNetWire`); `drivers/virtio`'s
            `Tools/BlockQTest` imports kernel modules as a host test harness,
            as before.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "11944-11964")

        DocMarkdown(#"""
        §4.2, right column, "DNS resolution, TLS, QUIC, VPN protocols,
            Wi-Fi management": no source of `tarwin-net` names DNS, TLS or
            QUIC (searched as words), so the kernel's stack stops where the
            table says. "DeviceKit's manager (matching, power policy,
            restart)": `tarwin-device/Sources/TarwinDeviceKit` (not in the
            kernel's module list, see above). "The compile service and its
            JIT and finalizer", "System services": no package under
            `tessera-packages/tarwin/` is one of them as a Tarwin process;
            the top-level `init`, `presence` and `devicekitd` packages are the
            current system's (`package.kira`) and were not read here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "11965-11974")

        DocMarkdown(#"""
        §4.2, the boot-critical row, the three gaps of 2557 searched for
            again. **All three stand.** "CRB ... firmware TPMs": no source
            under `tessera-packages/tarwin/` names CRB or a command-response
            buffer, and none reaches a firmware TPM by a secure-world call;
            the transports are `TPMFIFO` and, since 5338, the hosted window
            (§5). "The SoC secure element's mailbox": the secure element is
            still a protocol or an opaque reference where it is needed
            (`tarwin-panic/Sources/TarwinPanic/Recovery.swift:47`,
            `tarwin-panic/recovery/Sources/TarwinPanicRecovery/Erase.swift:8`,
            `tarwin-security/Sources/TarwinSecurity/VolumeKeys.swift:155`),
            with no mailbox driver behind any of them. Since BO-080 there is a
            driver, `SecureElementMailbox`
            (`tarwin-boot/Sources/TarwinBoot/SecureElement.swift`), used by
            `tarboot`'s raw payload (`tarboot/soc/RootOfTrust.swift`) and run
            against the hosted machine's secure element in
            `tarboot/tests/SecureElement`; the three places above are not yet
            bound to it, and that part of the gap stands. "UEFI runtime
            services": the only sources that read the runtime-services table
            are `tarboot`'s (`tarboot/Sources/Tarboot/FirmwareExit.swift:195`,
            `FirmwareSecurity.swift`, `uefi/Support.swift`), before the
            handoff; no kernel package reads the UEFI system table address
            the boot information block carries (Appendix A.1, offset 48) to
            call one. The watchdog is no longer aarch64's alone:
            `tarwin-panic/Sources/TarwinPanic/ChipsetWatchdog.swift`,
            `GenericWatchdog.swift` and `SoCWatchdog.swift`. "Early console
            (UART or firmware framebuffer, debug images only)": the
            framebuffer console refuses anything but a debug image
            (`tarwin-boot/Sources/TarwinBoot/DebugConsole.swift:32`,
            `guard debugImage`); its one caller is the stage-0 kernel
            (`tessera/build/tarwin-stage0/Kernel/Entry.swift:70`), not the
            linked kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "11975-12005")

        DocMarkdown(#"""
        §4.3 rule 2 ("receive it as handles to privileged resources ...
            never by identity"): the kernel packages' sources were searched
            for a decision taken on a service's name (a comparison with
            `tessera.init` or another `tessera.` name, an `isLauncher` or
            `isInit` test). The only matches are `tarboot`'s and the W0
            verifier's lookup of boot-set members by path
            (`tarboot/Sources/Tarboot/BootSetInventory.swift:165`, `:264`;
            `tarwin-loader/w0/Sources/TarwinW0Verify/Stage1.swift:109`),
            which choose what is loaded and grant nothing. No authority by
            identity was found.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "12006-12015")

        DocMarkdown(#"""
        §4.3 rule 3 states no rule of its own beyond sections 6.4 and
            25.6; see those entries.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "12016-12017")

        DocMarkdown(#"""
        Status stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "12018-12018")

        DocMarkdown(#"""
        Folded at 7347 (AH-059, the change of 7341; read, tests not run),
          §4.2's firmware interfaces and §5.2 ("the UEFI system table (through
          which the kernel reaches the runtime services)").
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "12020-12022")

        DocMarkdown(#"""
        The hosted machine has a model of the firmware's side:
            `HostedRuntimeServices`
            (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/RuntimeServices.swift:329`),
            installed with `installRuntimeServices` (`:985`) and reached
            through `HostedRuntimeServicesAccess` (`:1008`): variables
            (`getVariable` `:1054`, `nextVariable` `:1065`, `setVariable`
            `:1075`, `queryVariableInfo` `:1088`), time and wake-up time
            (`:1098` to `:1154`), the virtual address map (`:1189`, `:1195`),
            `resetSystem` (`:1212`) and capsules (`:1224`, `:1240`). A platform
            reset reaches it from `Reset.swift:169`.
            `RuntimeServicesTests.swift` has 16 tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "12023-12033")

        DocMarkdown(#"""
        AH-059 records that authenticated variables are checked with
            HMAC-SHA256 under an enrolled key in place of PKCS#7 signatures;
            that is a property of the model, not of a kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "12034-12036")

        DocMarkdown(#"""
        **Gaps that stand.** This is the firmware the tests of a caller
            would run against, and there is no caller: no source outside
            `tarwin-arch-hosted` names `HostedRuntimeServices` or
            `installRuntimeServices`. Status stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "12037-12040")
    }
}
