import DocKit

/// Specification audit for §29, Updates and soft reboot. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 31493–32522.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§29 Updates and soft reboot — Mechanism", path: "tarwin/spec-audit/systems/29-updates-and-soft-reboot")
enum Section29UpdatesAndSoftRebootAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 31493–32522. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "31493-32522")
            .docAttribute("audit-source-sha256", "eca04111769493d4ccda43ad8710ed3325d8d83ddb9ed4ca05d3c64774d2fa77")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16189; read, not run), §29.1. `tarwin-image`
          publication validation is now an independent package and command: both slots'
          boot objects authenticate against caller roots and boot-driver inventory,
          manifests/signatures/deltas agree on roots, security version, sizes and
          hashes, edition base roots are checked, partial publication objects are
          rejected, and image streams are validated without holding whole images in
          memory. This is release-tooling validation, not proof of installation,
          rollout or soft reboot on a device. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "31495-31502")

        DocMarkdown(#"""
        Folded at 16161 (the change of 15982; read, not run), §29.2 and §29.3. UP-065
          and UP-066 are now central: system-service restart orders stops and starts
          while preserving exact binding ownership across failures, and staged
          train-download bytes restore only the authenticated prefix the checkpoint
          covers rather than scanning or trusting the whole staging file. The
          corresponding implementation changes were already folded when they landed;
          this sequence repairs the central evidence record. No update-service behavior
          changed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "31504-31511")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15779, UP-066; read, not run),
          §29.1. A download store now restores staged bytes as well as the
          checkpoint: `TrainDownloadStore.loadStaged` copies an exact durable
          range back into staging memory (or answers without copying when the
          store's memory is itself durable), and `storedTrainDownload` restores
          in two phases — first the fixed manifest/signature-capacity prefix
          needed to authenticate the manifest, then the contiguous artifact
          prefix bounded by the authenticated manifest and the checkpoint's byte
          count. Bytes after that prefix are never read, a restore failure starts
          a new download, and `JournaledTrainDownloadStore` performs the exact
          backing read at the staging offset (`tarwin-update/Sources/TarwinUpdate/DownloadStore.swift`,
          `UpdateRound.swift`). Host tests and benchmark only; no update-service
          process runs it. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "31513-31525")

        DocMarkdown(#"""
        Folded at 15710 (the changes of 15610 and 15643; read, not run),
          §29.2. The restart half of a live activation lands:
          `SystemServiceRestart` stops services in the reverse of their start
          order and starts them again in that order over the service manager's
          process control, every stopped service releasing the snapshot binding
          it ran with and rebinding the current one, in pinned memory with
          nothing allocating
          (`tarwin-update/Sources/TarwinUpdateLive/ServiceRestart.swift`; the
          UP-065 decision, whose decisions.md row is among those lost on main —
          this round's header), benchmarked, with compile-service restart tests
          over the noncopyable manager. Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "31527-31537")

        DocMarkdown(#"""
        Folded at 14905 (the change of 14874, UP-062; read, not run): the
          update service's download backing over storage is now
          `FileTrainDownloadBacking` in the user-space module `TarwinUpdateFiles`
          (`tarwin-update/Sources/TarwinUpdateFiles/FileTrainDownloadBacking.swift`):
          one already open LibTessera File handle, one completion port private to
          the backing, one operation at a time. Every asynchronous file operation
          is submitted with a fresh key and the call waits for exactly that
          successful completion before answering, keeping the caller's buffer list
          in place for the kernel operation without a copying layer; a nonzero
          short transfer, synchronous refusal, completion error, wrong key or kind,
          split completion or bad transfer count fails with the structured cause in
          `lastError`, and `flush` is `File.sync`. This gives §29.2's download a
          storage backing honest about LibTessera's memory-validity rule where the
          in-memory backing could not scale to a train; the download still has no
          whole-image fallback (TW-043) and no endpoint composition outside tests.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "31539-31554")

        DocMarkdown(#"""
        Folded at 13808 (the change of 13755, UP-058; read, not run), §29.2's
          snapshot table. `LiveSnapshots` now holds one system-image root in at
          most one entry: activating a root that is already live makes that entry
          current, preserves the bindings of processes already running from those
          bits, and retires the superseded current entry at once when it has no
          users (`tarwin-update/Sources/TarwinUpdate/LiveActivation.swift:96` to
          `:140`). `activateSystemSnapshot` preflights that reuse before measuring
          or mounting (`:190` to `:216`), and the package decision records one
          mount ownership for an already mounted root rather than one ownership per
          activation. **Gaps:** this remains update-package mechanism with host
          tests, not a service composition in a booted kernel; separately, central
          `docs/decisions.md` lacks the UP-058 row although the package decision
          file has it (section 38). No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "31557-31569")

        DocMarkdown(#"""
        Folded at 13659 (the change of 13625; read, not run): unsafe update
          measurement and platform train-authority calls now state their memory
          invariants locally — serialized measurement state, a valid exclusive log,
          pinned authenticated boot-set bytes and disjoint aligned scratch. This is
          kernel-profile evidence hygiene for the update implementation; it changes
          no update semantic and does not compose the service into a kernel. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "31571-31577")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13406 and 13515; read, not run), §29.1.
          `EndpointTrainConnection` gives the update service a real
          LibTessera-endpoint train transport: one TCP endpoint and private
          completion port, one operation at a time, exact completion keys, truthful
          short receive/send and structured errors (UP-056). Publication into a
          non-empty sink now first withdraws every stale train manifest and exactly
          named `FROM-<root>` edition before replacing the first boot set (UP-057),
          closing the reproduced stale-edition failure recorded here at 10344. The
          transport is still user-space package evidence, not a composed update
          service running over a kernel network endpoint, and the withdrawal policy
          correctly chooses correctness over continuous availability of the output
          directory. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "31579-31590")

        DocMarkdown(#"""
        Folded at 13072 (QE-022, the change of 13006; read, not run), §29.3's
          end-to-end evidence. `conformance/e2e/soft-reboot.sh` runs the real
          QEMU soft-reboot probe composition on one, several or all three
          architectures over the end-to-end harness's reusable one-state tree
          snapshot. The probe chain verifies and measures the next boot set,
          extends PCR 12, parks and releases the second processor, enters the new
          kernel through the reserved trampoline and validates the handoff. Its
          own recorded boundary is exact: it is not linked into the composed
          kernel image, and no real services or applications take part in the
          save-and-stop phase. It is therefore probe-chain evidence for §6.4 rule
          3 and §29.3, not a production soft-reboot pass.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "31592-31602")

        DocMarkdown(#"""
        Package `tarwin-update` (decisions UP-001 to UP-027), host tests
          `tarwin-update/tests/TarwinUpdateTests`, benchmark
          `tarwin-update/Sources/tarwin-update-bench`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "31603-31605")

        DocMarkdown(#"""
        §29.1: `tarwin-update/Sources/TarwinUpdate/TrainInstall.swift`
          (`verifyTrain`, `installTrain`: verify manifest, boot set and delta, apply
          the delta to a snapshot in the slot not running, arm the slot); train
          manifest `TrainManifest.swift`; delta `SystemDelta.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "31606-31609")

        DocMarkdown(#"""
        §29.2: path choice from the manifest's change flags `UpdatePath.swift`
          (`updatePath`); activation without reboot, per-process snapshot bindings
          and retirement "when no process uses it" `LiveActivation.swift`
          (`LiveSnapshots`, `activateSystemSnapshot`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "31610-31613")

        DocMarkdown(#"""
        §29.3: the sequence of steps 1 to 3 and the boot information block for the
          next kernel `SoftReboot.swift` (`softReboot`, `softRebootBootInfo`); step 4's
          3 s target as a check on two instants (`softRebootWithinTarget`, UP-014).
          PCR 12: `tarwin-boot/Sources/TarwinBoot/RootMeasurement.swift:11`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "31614-31617")

        DocMarkdown(#"""
        **Gaps:** every collaborator is a protocol declared in the package
          (`TrainAuthority`, `SystemSnapshotStore`, `BootSetStore`,
          `LiveActivationPlatform`, `SoftRebootPlatform`). Since 2441 one has an
          implementation: `TrfsSlotVolumes` (`SystemVolume.swift:85`, UP-018) is the
          `SystemSnapshotStore` over TRFS media, applying a delta as sectors appended
          past the published tail and publishing by the anchor; its tests install
          onto a real `TrfsVolume`. The others are implemented only in the package's
          tests. The update service's own work exists as `TrainDownload` and
          `applyDownloadedTrain` (`UpdateService.swift`, UP-023, UP-024: resumable
          download checked against the signed manifest, install, live activation),
          but no process runs it and no transport implements `TrainTransport`.
          `EspBootSets.swift` (UP-027) writes a slot's archive and detached
          signature to the EFI system partition at the paths `tarboot` opens; its
          tests read them back through `Tarboot`'s path and the TRFS package's FAT
          reader, but no running kernel hands it the partition's block device.
          There is no
          block device handed to `TrfsSlotVolumes` in a running kernel, no service
          restart on the new snapshot (§29.2), and for §29.3 no DeviceKit quiesce.
          The memory reserved for soft reboot, the next kernel's memory map
          (`SoftRebootMemory.swift`, UP-020), the reserved trampoline for the three
          ISAs (`tarwin-update/trampoline/`, `SoftRebootJump.swift`, UP-021) exist in
          the package, and `tarwin-update/tests/SoftRebootProbe/run.sh` performs a
          soft reboot on QEMU for aarch64, x64 and rv64 with a second processor
          parked through PSCI, INIT and SBI HSM (UP-022). That probe uses a model
          TPM and slot variable, a probe boot-set container instead of the §6.3
          archive, and stops the clock when the new kernel has accepted the handoff,
          so step 4's target up to "system services running again" is unmeasured.
          Nothing in the kernel image reserves the range or calls `softReboot`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "31618-31645")

        DocMarkdown(#"""
        At 2450: the PCR 11 and PCR 12 measurements of an update go through
          TarwinBoot's TPM port (`tarwin-update/Sources/TarwinUpdate/Measurement.swift`,
          `UpdateMeasurements`, UP-019), and live activation mounts the system
          image by TRFS's measured mount (`LiveActivation.swift`). The platform
          protocols of the package (`BootSetStore`, `LiveActivationPlatform`,
          `SoftRebootPlatform`, `TrainAuthority`, `RequiredDriverInventory`) still
          have conformers only in host tests, and `TarwinUpdate` is not in the
          linked kernel's module list (Overall 4).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "31646-31653")

        DocMarkdown(#"""
        Re-read at 2573. The path choice is as written
          (`tarwin-update/Sources/TarwinUpdate/UpdatePath.swift:45`): a firmware or
          `tarboot` change reboots through firmware (last sentence of §29.3); live
          activation only when the train records no kernel change and the running
          kernel and system-call table are the train's, digest for digest (§29.2);
          otherwise soft reboot inside the handoff window (§33.4). **Gap, §29.2
          ("Each train records whether its kernel and LibTessera's system-call
          table differ"):** the comparison takes the running side as
          `RunningSystem` (`UpdatePath.swift:6`: train, slot, kernel digest, table
          digest), which only the benchmark, the soft-reboot probe and the tests
          construct. Nothing computes a digest of the generated call table
          (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift`) for it: the
          `call-index` tool writes the table and no digest, so a kernel has no
          value to report.
          Closed as a mechanism at 2618 (UP-030, UP-031; read at 2620): the
          table has a digest (`SystemCallTableHasher`,
          `tarwin-update/Sources/TarwinUpdate/CallTable.swift:15`), generated
          from `CallNumbers.swift` into `runningSystemCallTable`
          (`RunningCallTable.swift:6`) and held to it by a test
          (`tests/TarwinUpdateTests/RunningSystemTests.swift:97`); the kernel
          digest is the one the boot set's archive records for its kernel member
          (`TarwinUpdateAuthority/RunningKernel.swift:33`), and the installer and
          soft reboot refuse a train whose manifest names another kernel than
          its boot set carries (`TrainInstall.swift:194`, `SoftReboot.swift:230`).
          `runningSystem` (`RunningKernel.swift:48`) builds the running side from
          the boot set the boot information block names. **Gap that remains:**
          no kernel calls `runningSystem`; outside the package its only users
          are tests and the benchmark, `TarwinUpdate` is not in the linked
          kernel, and the generated digest is of the source table, with nothing
          yet holding a linked image's dispatch table to it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "31654-31683")

        DocMarkdown(#"""
        At 2594 (UP-028, landed at 2586), §29.1 with §6.3 and §6.5: a train's
          manifest (revision 3) names the slot its boot set is for. A system takes
          only the manifest for the slot it is not running from: the download
          refuses another before it requests a payload byte
          (`tarwin-update/Sources/TarwinUpdate/UpdateService.swift:195`,
          `wrongSlot`), the installer before it writes
          (`TrainInstall.swift:162`), and both the installer and soft reboot
          require the authenticated boot set to name that slot
          (`TrainInstall.swift:181`, `SoftReboot.swift:232`, `bootSetMismatch`).
          Before it, the one boot set of a train was written to whichever slot
          was inactive, and `tarboot`, which admits a set only in the slot its
          signed configuration names (`tarboot/Sources/Tarboot/BootConfiguration.swift:59`,
          BO-019), refused it on every device running from the slot the set was
          built for. The specification did not say how the signed slot of §6.3
          and the selection of §6.5 compose; it does now (TW-035, see
          "Corrections"). The `update` target of `conformance/fuzz` holds the
          installer to it (FZ-015, §34). **Gap, §6.5 rule 4:** the recovery boot
          set "can reinstall both slots", which under TW-035 needs a boot set
          signed for each of A and B. Since 2641 the reinstallation exists
          (`reinstallSlot`, `Sources/TarwinUpdate/RecoveryReinstall.swift:54`,
          UP-032: one manifest, boot set and whole system image per slot, see
          §6); nothing builds a recovery image that carries or fetches them. The other gaps of this section are unchanged:
          `TrainTransport`, `LiveActivationPlatform` and `SoftRebootPlatform`
          have conformers only in tests, the benchmark, the fuzz harness and the
          soft-reboot probe (searched at 2594; `EspBootSets` is the one
          `BootSetStore` in the package's sources).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "31684-31709")

        DocMarkdown(#"""
        At 2600 (UP-029, landed at 2598), §29.1 ("verifies them"):
          `TrainAuthority` has its implementation for a real installation,
          `PlatformTrainAuthority`
          (`tarwin-update/Sources/TarwinUpdateAuthority/PlatformTrainAuthority.swift:93`):
          a boot set is authenticated by `tarboot`'s own operations, the
          manifest's detached signature against the same enrolled roots and
          revocation list, and the anti-rollback floor is the TPM counter
          `tarboot` reads. **Gap:** only the benchmark and the tests construct
          one (searched for `PlatformTrainAuthority(`); no process runs the
          update service, as above.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "31710-31719")

        DocMarkdown(#"""
        At 2714 (AH-040, landed at 2712), §29.3 step 3 ("masks interrupts, parks
          secondary CPUs, and jumps through a reserved trampoline into the new
          kernel"): the hosted machine has the jump,
          `HostedMachine.enterKernel(blockAddress:quiesceStarted:)`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SoftReboot.swift:117`).
          It is refused unless the calling CPU has interrupts masked, every other
          CPU is parked, stopped or offline and memory is not in self-refresh;
          memory, the counter and an armed watchdog carry over, no reset is
          indicated, and the next machine on the same `HostedResetDomain` reads
          the entry once (`takeKernelEntry`, `:56`). `HostedSoftRebootHardware`
          has the four members of `SoftRebootPlatform` that need only the machine.
          **Gap:** it does not conform to `SoftRebootPlatform`
          (`tarwin-update/Sources/TarwinUpdate/SoftReboot.swift:48`), whose other
          members (applications, boot set, measurement, devices) "the kernel
          composition adds"; no package outside `tarwin-arch-hosted` names
          `HostedSoftRebootHardware` or `takeKernelEntry`, so `softReboot` has
          still run only against test platforms and the probe.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "31720-31736")

        DocMarkdown(#"""
        UP-034 closes that gap inside `tarwin-update`: target
          `TarwinUpdateHosted`
          (`tarwin-update/Sources/TarwinUpdateHosted/HostedSoftReboot.swift`) has
          `HostedSoftRebootPlatform`, a `SoftRebootPlatform` over
          `HostedSoftRebootHardware`, the reset domain's memory, a `BootSetStore`
          and `UpdateMeasurements`, and `acceptHostedSoftReboot`, which the entered
          kernel runs on `takeKernelEntry`. `HostedSoftRebootTests` install a
          signed train with `PlatformTrainAuthority`, soft reboot a four-CPU
          machine with running secondaries and have a second machine on the same
          reset domain accept the entry (block read by `readHandoff`, boot set and
          kernel image held to the PCR 12 event, held CPUs started, the three
          seconds evaluated on the carried counter); a device that will not
          quiesce and a CPU that cannot be parked end without a jump, and a
          changed image, boot set, PCR or an out-of-window producer are refused
          on arrival. **Gap:** the lifecycle and device members are the test's
          models, the TPM and slot store are models, and the "next kernel" is the
          arrival check on a second hosted machine, not a linked kernel started
          from the placed image; step 4's "system services running" is an instant
          the test supplies.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "31737-31755")

        DocMarkdown(#"""
        §29.2 at 2869 (folded at 2904): `runningSystemCallTable`
          (`tarwin-update/Sources/TarwinUpdate/RunningCallTable.swift:6`) was
          regenerated for the 176-call table, as that change's title states
          (the earlier value was not recomputed here). The file is generated by
          a tool that is run by hand, and what holds it to `CallNumbers.swift`
          is a host test (`tests/TarwinUpdateTests/RunningSystemTests.swift`),
          not the kernel build. So a change to the call table can land with the
          digest of the table before it, and a kernel built from main in that
          interval reports a digest that does not describe the table it serves;
          §29.2's comparison would then judge a train against the wrong value.
          Closed at 3578 (UP-037, folded at 3607; read, not built): the value
          is no longer a checked-in file. A build-tool plugin
          (`tarwin-update/Plugins/CallTableDigest/plugin.swift`, named by the
          `TarwinUpdate` target, `Package.swift:24`) runs
          `tarwin-call-table-digest` on `CallNumbers.swift` in every build, and
          the hasher moved to `TarwinUpdateDigest` so the tool does not depend
          on the module it generates for; `RunningCallTable.swift` is gone. A
          freestanding compile has to run the tool itself, as
          `tests/SoftRebootProbe/build.sh` does. `runningSystemCallTable` is
          read by `TarwinUpdateAuthority/RunningKernel.swift:78` and the probe
          train tool only: the gap that no kernel calls `runningSystem` stands,
          and `tessera/build/tarwin-kernel` does not compile `TarwinUpdate`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "31757-31778")

        DocMarkdown(#"""
        §29.1 folded at 3028 (UP-035, the change of 2918; read, tests not
          run). A train downloaded while another waits for its reboot no
          longer has to be refused: `PendingTrainPolicy`
          (`tarwin-update/Sources/TarwinUpdate/TrainInstall.swift:221`) is
          `.keep` by default (the install is refused with `updatePending`) and
          `.supersede` replaces the waiting train in the inactive slot;
          `applyDownloadedTrain` (`UpdateService.swift:281`) passes
          `.supersede` (`:296`). The specification does not say which of the
          two a second download gets; UP-035 records the choice. **Gap that
          stands:** `applyDownloadedTrain` has no caller outside the package's
          tests, as the rest of the update service (no update service process
          exists).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "31779-31790")

        DocMarkdown(#"""
        §29.1 with §6.5 rule 4 and §30.3, folded at 3525 (UP-036, the change
          of 3037; read, tests not run). The update path's first
          `TrainTransport`: `EspTrainSource`
          (`tarwin-update/Sources/TarwinUpdate/EspBootSets.swift:860`) reads a
          slot's train (manifest, signature, boot set, its signature and the
          whole system image) as five files of `\EFI\TARWIN\TRAIN` on a FAT
          volume, and `TrainDownload.advance(…restoring:)` is the download
          recovery uses. `repairSlot`
          (`Sources/TarwinUpdate/RecoveryReinstall.swift:109`) takes a verified
          train, takes the slot out of the boot order, keeps the system volume
          only when every sector compares equal to the image's and the boot set
          only when it reads back with the manifest's digests, rewrites what
          fails and arms the slot; `restoreSlot(from:repair:)` (`:141`) is
          either operation from a completed download. **Gaps that stand:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "31791-31804")

        DocMarkdown(#"""
        `EspTrainSource` is constructed only by the package's tests and its
            benchmark (`Sources/tarwin-update-bench/main.swift:590`); no
            recovery boot set is built that carries such a volume.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "31805-31807")

        DocMarkdown(#"""
        It is still the only transport: nothing fetches a train over the
            network stack, so §29.1's "downloads" has a source only on carried
            media.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "31808-31810")

        DocMarkdown(#"""
        UP-036 states a limit the specification does not: a FAT file is
            below 4 GiB, so a larger system image is not carried this way.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "31811-31812")

        DocMarkdown(#"""
        UP-036's rationale cites §30.3 as having recovery "fetch what it
            restores". §30.3 is one sentence ("can repair or reinstall both
            slots, erase the device after confirming the user's credential, and
            export diagnostics") and names no source for what is reinstalled;
            the decision supplies one. The citation is in a file this audit
            does not own.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "31813-31818")

        DocMarkdown(#"""
        This `repairSlot` and the one section 30 records at 3525
            (`TarwinPanicRecovery.repairSlot`) are two different repairs under
            one name: see that entry.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "31819-31821")

        DocMarkdown(#"""
        Folded at 4484 (UP-040, the change of 4433; read, tests not run),
          §29.1 ("The update service downloads a train's boot set and system
          image delta"): the gap above, "It is
          still the only transport: nothing fetches a train over the network
          stack", is closed in the package. `HttpTrainSource`
          (`tarwin-update/Sources/TarwinUpdate/HttpTrainSource.swift:68`) is a
          `TrainTransport` that reads each range of a train's five objects with
          one HTTP/1.1 `GET` and a `Range` field (`read`, `:120`), delivers a
          `206` body only when its `Content-Range` starts at the offset asked
          for, allocates nothing, and reports anything else as an interruption
          the resumable download continues from; tests
          `tarwin-update/tests/TarwinUpdateTests/HttpTrainSourceTests.swift`.
          **Gaps that stand:** `TrainConnection`, the byte stream it reads
          through, has no conformer outside the tests and the benchmark
          (`Sources/tarwin-update-bench/main.swift:417`): nothing connects it
          to an `Endpoint` of the network stack, and UP-040 states that "no
          secure channel is implemented here" and that redirects are not
          followed. The specification names no protocol for the download and no
          rule on its confidentiality; the decision supplies HTTP range
          requests and leaves the channel to the update service, which does not
          exist as a program.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "31822-31842")

        DocMarkdown(#"""
        **Re-read at 4842** (clause by clause, caller by caller; sources
          read; `SystemVolumeTests` and `SupersedeTests` run here with the
          suite the filter also matched, 19 tests in 3 suites passed). Paths
          are under `tarwin-update/Sources/TarwinUpdate/` unless they say
          otherwise.
          **Callers.** No kernel composition compiles or calls `TarwinUpdate`:
          no source under `tessera/build/tarwin-kernel`,
          `tessera/build/tarwin-hosted`, `tessera/build/tarwin-stage0` or
          `tessera/build/tarwin` names `TarwinUpdate`, `softReboot`,
          `installTrain` or `runningSystem`. `installTrain`
          (`TrainInstall.swift:244`), `applyDownloadedTrain`
          (`UpdateService.swift:300`), `softReboot` (`SoftReboot.swift`) and
          `activateSystemSnapshot` (`LiveActivation.swift`) are called by the
          package's tests, `tarwin-update-bench`, the fuzz harness
          (`conformance/fuzz/Sources/UpdateFuzz/`) and the soft-reboot probe;
          the recovery program calls `repairSlot`, `restoreSlot` and
          `reinstallSlot`
          (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/BothSlots.swift:147`,
          `:172`, `Slots.swift:157`). No program is "the update service" of
          §29.1.
          **§29.1, the delta's base (gap, and the specification corrected,
          TW-043).** §29.1 has the service apply "the delta to a TRFS snapshot
          in the inactive slot" and, until this sequence, did not say which
          snapshot a delta is from. `TrfsSlotVolumes.begin` appends only when
          the inactive slot's volume publishes exactly the delta's base root
          and first unused sector (`SystemVolume.swift:123`, UP-018), and
          `installTrain` otherwise refuses with `baseSnapshotMissing`
          (`TrainInstall.swift:271`–`272`). The inactive slot does not hold the
          train before the new one in general: a system that took train 1 by
          reboot runs it from B while A holds train 0, so a delta of train 2
          built on train 1 is refused in A; after activations without reboot
          (§29.2) the inactive slot holds the newest train. Against the
          paragraph §29.1 gained: (a) nothing asks for a train by the root the
          inactive slot holds: `HttpTrainSource` takes a `prefix` from its
          caller (`HttpTrainSource.swift:85`) and UP-040 leaves "the delta from
          which base" to "the publisher's layout"; `state(of:)`
          (`SystemVolume.swift:103`), which would give the root, has no caller
          in the sources; (b) `TrainDownload.advance`
          (`UpdateService.swift:172`) refuses `trainNotNewer`, `wrongSlot` and
          `stagingTooSmall` (`:210`–`:222`) after it authenticates the manifest
          and does not compare the manifest's base root with the slot, so a
          delta with another base is downloaded whole and refused at install;
          (c) the update path has no whole image: a delta with a zero base is
          accepted only onto a formatted volume (UP-003;
          `SystemVolumeTests.aWholeImageInstallsOntoAFormattedVolume`), and
          only recovery formats a slot (`RecoveryReinstall.swift:216`).
          The tests give the inactive slot the base
          (`SystemVolumeTests.swift:125`, `:185`; `SupersedeTests.swift:141`
          sends both trains to slot B); none installs two trains with a reboot
          between them.
          **Closed in `tarwin-update` at 5736 (UP-043):** (a), (b) and (c) no
          longer hold; see the fold of 5751 at the end of this section. What
          stands: no program is the update service that would call it.
          **§29.2.** `updatePath` (`UpdatePath.swift`) returns live activation
          only when the manifest's kernel flag is clear, its previous train is
          the running train, and its kernel digest and system-call table equal
          the running system's, which is "whether its kernel and LibTessera's
          system-call table differ from the previous train's". Gaps that
          stand: `LiveActivationPlatform` has no conformer outside the tests
          and the benchmark, so no system service is restarted "on the new
          snapshot"; `LiveSnapshots.bindNewProcess`
          (`LiveActivation.swift:65`) and `releaseProcess` are called by the
          benchmark and the tests alone, so no process creation binds a process
          to a snapshot and "running applications continue on the old snapshot
          until they next launch" and "retired when no process uses it" have no
          kernel user.
          **§29.3.** The order in `softReboot` is that of steps 1 to 3:
          termination and the deadline, then the boot set loaded, its digest
          and signature checked and PCR 12 extended, then `quiesceDevices`,
          `stopProcesses`, `maskInterrupts`, `parkSecondaryCPUs`,
          `prepareHandoff` and `enterKernel`. Gaps that stand:
          `SoftRebootLifecycle` and `SoftRebootDevices` conform only in the
          benchmark (`Sources/tarwin-update-bench/main.swift:868`, `:874`);
          `HostedSoftRebootPlatform`
          (`Sources/TarwinUpdateHosted/HostedSoftReboot.swift:77`) is
          constructed by the benchmark and the tests; no kernel reserves the
          memory of "loads the new boot set into reserved memory"; the linked
          kernels read the handoff without the train history
          (`tarwin-boot/Sources/TarwinBoot/HandoffReader.swift:7`, called from
          `tessera/build/tarwin-stage0/Kernel/Entry.swift:20` and
          `tarboot/soc/qemu/kernel/Main.swift:184`), so the rule of §33.4 on
          the blocks a kernel accepts is not applied where a kernel starts,
          and none reads the soft-reboot bit of Appendix A.1, which only
          `acceptHostedSoftReboot` checks (`HostedSoftReboot.swift:284`). Step
          4's target is measured by the hosted benchmark and on no reference
          device.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "31844-31929")

        DocMarkdown(#"""
        Folded at 5495 (UP-041, the change of 5390; `DeviceQuiesceTests`
          run here, 9 tests passed), §29.3 step 3 ("DeviceKit quiesces every
          device"). **The statement above, "for §29.3 no DeviceKit quiesce",
          is superseded as far as the package goes.** `SoftRebootDeviceKit`
          (`tarwin-update/Sources/TarwinUpdateDevices/DeviceQuiesce.swift:104`)
          is a `SoftRebootDevices` (`Sources/TarwinUpdate/SoftReboot.swift:89`)
          over the kernel's `HardwareRegistry`: `quiesceDevices` (`:143`)
          builds the device power plane from the registry's committed
          snapshot and runs the restart transition of section 26.3 over it,
          asking the DeviceKit manager through a `DeviceManagerLink` to stop
          each device with the reason `restart`, dependents before their
          providers, within one suspend budget. A refusal, a device that does
          not answer, a registry that changed meanwhile (`:184`) or one with
          no plane fails the step, the devices already stopped are resumed,
          and `softReboot` returns `fullRebootRequired(.quiesce)`
          (`SoftReboot.swift:254`). The tables are carved from memory the
          caller pins (`SoftRebootQuiesceStorage`), so the step allocates
          nothing.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "31931-31948")

        DocMarkdown(#"""
        **Gap that stands (§29.3 step 3):** `SoftRebootDeviceKit` is
            constructed by the benchmark
            (`Sources/tarwin-update-bench/main.swift:1011`) and the tests
            alone, and `DeviceManagerLink`
            (`tarwin-power/Sources/TarwinPowerDevices/DeviceSleepDriver.swift:5`)
            has one conformer outside tests, the benchmark's `BenchManager`
            (`main.swift:978`). No kernel hands the step its registry, pins
            its storage or carries its requests to a DeviceKit manager, so no
            device is quiesced by a soft reboot on any target; the QEMU probe
            (`tests/SoftRebootProbe`) has no devices to stop.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "31949-31958")

        DocMarkdown(#"""
        Not in the specification, chosen by UP-041 and recorded here: a
            device that arrives or leaves during the quiesce fails it; every
            failure of the step leaves devices running. The second holds for
            the quiesce only. `softReboot` goes on to `stopProcesses`,
            `maskInterrupts`, `parkSecondaryCPUs` and `prepareHandoff`
            (`SoftReboot.swift:255` to `:258`), and a failure of parking,
            placement or the boot block returns `fullRebootRequired` after a
            successful quiesce, when `restoreDevices` refuses
            (`DeviceQuiesce.swift:211`, `end != .quiesced`): the full reboot
            of §29.3's last sentence then starts with every device stopped,
            every process stopped and interrupts masked. §29.3 does not say
            in what state a failed soft reboot hands over to the reboot
            through firmware; UP-041's reason for restoring devices ("which
            needs devices running to shut down in order") covers the first
            case and not this one. Open question 33.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "31959-31973")

        DocMarkdown(#"""
        Status stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "31974-31974")

        DocMarkdown(#"""
        Folded at 5609 (UP-042, the change of 5535; read, tests not run),
          §29.1 with §33 rule 3 (the Driver API window): the inventory a train
          is verified against can now be the DeviceKit manager's own report.
          `DeviceKitRequiredDrivers`
          (`tarwin-update/Sources/TarwinUpdateDrivers/RequiredDrivers.swift:29`)
          is a `RequiredDriverInventory` over the manager's
          `[RequiredDriverAPI]`; `admission(of:)` (`:54`) is DeviceKit's
          `admitTrainUpdate` for the train's Driver API month and lists every
          blocking driver, and a parity test holds the update's window,
          DeviceKit's and the kernel's to one answer
          (`tests/TarwinUpdateTests/RequiredDriversTests.swift`). **Gap:** no
          source outside `tarwin-update` names `TarwinUpdateDrivers`; there is
          no update service process to hold the manager's report, and
          `PlatformTrainAuthority` (UP-029) is still given its driver names by
          its caller.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "31975-31989")

        DocMarkdown(#"""
        Folded at 5751 (UP-043, the change of 5736; `TrainEditionTests` run
          here, 9 tests passed), §29.1's second paragraph (TW-043), each of its
          three clauses:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "31990-31992")

        DocMarkdown(#"""
        "asks for a train by the root of the snapshot the inactive slot
            holds": `TrainDownload.advance(…holding:)`
            (`tarwin-update/Sources/TarwinUpdate/UpdateService.swift:193`)
            takes the root and tells the transport which edition its reads are
            of, `TrainTransport.ask(for:)` (`:39`) with `TrainEdition` (`:25`):
            `.delta(from:)` or `.wholeImage`. `SystemSnapshotStore`
            gained `publishedRoot(of:)` (`TrainInstall.swift:85`,
            `SystemVolume.swift:107`) to supply it. Over HTTP the delta's
            manifest, signature and delta are under `FROM-<64 hexadecimal
            digits of the root>/` below the train's prefix
            (`HttpTrainSource.swift:107`–`110`, `:198`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "31993-32003")

        DocMarkdown(#"""
        "takes the train's whole system image when no delta from that
            snapshot is published": a manifest that ends at offset zero is an
            edition not published, and the download asks again for the whole
            image (`UpdateService.swift:236`–`246`); a slot that holds no
            snapshot is given the whole image without asking for a delta
            (`:225`–`227`). `installTrain` applies a whole image to a slot that
            holds another snapshot by taking the slot out of the boot order,
            formatting its volume and installing (`TrainInstall.swift:291`–
            `316`); `aPowerCutWhileAWholeImageReplacesASlotLeavesTheRunningSlotNextAndARetryCompletes`
            cuts power at each write.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "32004-32013")

        DocMarkdown(#"""
        "refuses a delta whose base the inactive slot does not hold before
            it downloads the delta": `.baseNotHeld` on the authenticated
            manifest, before the boot set or the delta is fetched
            (`UpdateService.swift:283`–`290`;
            `aDeltaWhoseBaseTheSlotDoesNotHoldIsRefusedBeforeItIsDownloaded`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "32014-32018")

        DocMarkdown(#"""
        **Gap:** the caller that reads the root and passes it does not
            exist. `publishedRoot(of:)` is called by the benchmark only
            (`Sources/tarwin-update-bench/main.swift:195`), and
            `advance(…holding:)` by the benchmark and the tests; no program is
            the update service (the entry above), so on a device nothing asks.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "32019-32023")

        DocMarkdown(#"""
        Not in the specification, chosen by UP-043 and recorded here: (1) a
            whole image is refused, `.systemImageInUse`
            (`UpdateService.swift:226`, `:241`; `TrainInstall.swift:295`–`297`),
            when the inactive slot's volume is the one the running system image
            was activated from without a reboot (§29.2), because taking it
            would format the volume the system runs from; §29.1 says "takes"
            without this exception, and the device then stays on its train
            until it reboots. The case needs a publisher that has no delta
            from the train it last published a live activation for. (2) Media
            that carry a train carry the whole image only
            (`EspBootSets.swift:872`–`874`). (3) The form of the request over
            HTTP, which open question 30 asked about, is the path; the
            specification still names no download protocol.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "32024-32036")

        DocMarkdown(#"""
        UP-043 is a row of `tarwin-update/decisions.md:50` and not of
            `docs/decisions.md`, whose last update row is UP-042 (§1.4 rule 1;
            the count in the section 1 entry was made at 3717).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "32037-32039")

        DocMarkdown(#"""
        Folded at 6370 (UP-044, the change of 6358; read, `ProcessStopTests`
          run: 11 passed), §29.3 step 3 ("the kernel stops every process").
          The step has an implementation of its own: the protocol
          `SoftRebootProcesses`
          (`tarwin-update/Sources/TarwinUpdate/SoftReboot.swift:97`) and
          `SoftRebootJobStop`
          (`tarwin-update/Sources/TarwinUpdateProcesses/ProcessStop.swift:30`),
          whose `stopProcesses` (`:55`) freezes the root job through
          `tarwin-task`'s `JobFreezeController` and whose
          `resumeProcesses(releaseStop:)` (`:63`) thaws it. `softReboot` runs
          step 3 in the specification's order (`SoftReboot.swift:263`–`:265`:
          `quiesceDevices`, `stopProcesses`, `maskInterrupts`, then parking at
          `:266`). **Gaps:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "32040-32052")

        DocMarkdown(#"""
        `SoftRebootJobStop` is constructed only by the benchmark
            (`tarwin-update/Sources/tarwin-update-bench/main.swift:1126`,
            `:1135`) and tests. `JobTable` and `JobFreezeController` are
            constructed outside tests only by that benchmark and by
            `conformance/guest/Sources/GuestCases/Limits.swift`; no kernel
            composition has a job tree to freeze, so no process of a kernel is
            stopped by this step.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "32053-32059")

        DocMarkdown(#"""
        `softReboot` returns `fullRebootRequired(.parking)`,
            `(.placement)` or `(.bootBlock)` after the stop without calling
            `resumeProcesses` (`:266`–`:275`); UP-044 leaves the resume to the
            caller, and the only callers of `resumeProcesses` are the
            benchmark (`main.swift:1142`) and tests. Which component resumes
            the processes for the shutdown in order is open question 33.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "32060-32065")

        DocMarkdown(#"""
        UP-043 is now a row of `docs/decisions.md` (`:1549` at 6370), as is
          UP-044 (`:1550`); the sentence above that it is only in
          `tarwin-update/decisions.md` is superseded. Every row of
          `tarwin-update/decisions.md` is in the central file (compared by
          script).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "32066-32070")

        DocMarkdown(#"""
        Folded at 7069 (UP-045, the change of 6867; read, the probe and
          tests not run), §29.3 step 3 ("jumps through a reserved trampoline
          into the new kernel with a boot information block equivalent to
          `tarboot`'s") with §33 rule 4. What the entered kernel checks before
          it trusts its entry is now one allocation-free function,
          `acceptSoftReboot`
          (`tarwin-update/Sources/TarwinUpdateAuthority/SoftRebootArrival.swift:61`),
          over the machine's memory as that kernel reads it
          (`SoftRebootPhysicalMemory`, `:12`): it reads the block with the
          train window, requires the soft-reboot flag, holds the boot set in
          memory to the event log's last PCR 12 event and the log's replay to
          the TPM's PCR 12, and holds the image at the kernel's address to the
          boot set's `kernel` member; each refusal is a case of
          `SoftRebootArrivalRefusal` (`:18`). The hosted arrival
          (`Sources/TarwinUpdateHosted/HostedSoftReboot.swift:264`) and the
          QEMU probe's new kernel (`tests/SoftRebootProbe/New.swift:30`) call
          it in place of the two copies there were. The row is in both
          `tarwin-update/decisions.md` and `docs/decisions.md`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "32072-32089")

        DocMarkdown(#"""
        UP-045 decides what §29.3 leaves open (the section says how the
            new kernel is entered and nothing about what makes the block
            trustworthy). Not a defect of the specification: step 2 already
            has PCR 12 extended with the boot set's hash, which is what the
            check holds the entry to.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "32090-32094")

        DocMarkdown(#"""
        **Gap that stands.** Those are its only two callers. No module of
            `tarwin-update` is in the linked kernel's list
            (`tessera/build/tarwin-kernel/build-kernel.sh`), and the
            composition's entry does not ask whether its block came from a
            soft reboot: no linked kernel is the new kernel of §29.3, as no
            linked kernel is the old one (the entries above).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "32095-32100")

        DocMarkdown(#"""
        Folded at 7431 (UP-046, the change of 7425; read, tests run), §29.2
          ("system services restart on the new snapshot, new processes start
          from it, and running applications continue on the old snapshot until
          they next launch. The old snapshot is retired when no process uses
          it") with §6.4 rule 3 (PCR 11). `LiveActivationPlatform` has a
          conformer in a package source for the first time:
          `LiveSystemImages`
          (`tarwin-update/Sources/TarwinUpdateLive/LiveSystemImages.swift:60`),
          the system snapshots a running system has mounted, over the two
          slots' TRFS volumes.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "32102-32111")

        DocMarkdown(#"""
        `mountMeasured` (`:162`) finds the volume whose anchor publishes
            the root, the inactive slot's first, opens a second read-only
            mount pinned to that root through TRFS's `mountSystem`
            (`trfs/Sources/TRFS/SnapshotVolume.swift:229`), whose measure step
            extends PCR 11 through `SystemRootMeasurement` (`:16`; the
            kernel's `UpdateMeasurements` conforms, `:21`). A root no volume
            publishes, or a full table, is `absent` with nothing measured; a
            mount that fails after the measurement was asked for is `failed`.
            A root mounted already is measured again and shares the mount
            (`holds`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "32112-32121")

        DocMarkdown(#"""
        `restartServices` (`:205`) hands the snapshot table to a
            `SystemServiceManager` (`:45`) and unmounts every root the
            restart reported as left, whether or not all services came back;
            `releaseProcess` (`:144`) unmounts the snapshot a process's exit
            left without a user; `adoptBootSnapshot` (`:122`) takes over the
            snapshot the kernel mounted at boot.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "32122-32127")

        DocMarkdown(#"""
        Storage is seventeen caller-provided pages, nothing allocates, and
            the benchmark is in the same change (`tarwin-update-bench`,
            "live snapshot mount and unmount", `main.swift:1200`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "32128-32130")

        DocMarkdown(#"""
        Run here: `LiveSystemImagesTests` (9 tests passed): a train served
            beside the one applications still run from, two trains activated
            one after another on one volume, the refusals with nothing
            measured, a failed measurement and services that do not come back
            each needing a reboot.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "32131-32135")

        DocMarkdown(#"""
        UP-046 decides what §29.2 leaves open: where the new snapshot is
            found, how two snapshots of one volume are served at once, and
            that "retired" is unmounting (a TRFS volume only appends, so the
            space returns when the slot is next formatted). No contradiction
            with the specification was found and its text is unchanged.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "32136-32140")

        DocMarkdown(#"""
        **Gaps that stand.** `SystemServiceManager` has no conformer
            outside the tests and the benchmark (`BenchServices`,
            `ModelServices`), and nothing outside them constructs a
            `LiveSystemImages`: no service manager restarts a service, and no
            process creation calls `LiveSnapshots.bindNewProcess`, so the
            sentence of the 4842 re-read above that `LiveActivationPlatform`
            "has no conformer outside the tests and the benchmark" now reads:
            it has one, which nothing composes. No module of `tarwin-update`
            is in the linked kernel's list. The initializer's comment asks
            page-aligned storage and its guard accepts any 8-byte aligned
            address (`:79`, `:85`). In the table of "Boundary protocols",
            `LiveActivationPlatform` moves from the last column to "in a
            kernel or package source"; the table was not made again. The
            section stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "32141-32154")

        DocMarkdown(#"""
        Folded at 7798 (UP-047, the change of 7770; read, tests run), §29.3
          step 2 ("loads the new boot set into reserved memory, verifies it")
          and step 3 ("jumps through a reserved trampoline into the new
          kernel") with §7.5 and §7.6. Until this change the package verified
          the boot set (`PlatformTrainAuthority`, UP-029) and left its kernel
          image to `tarboot`, which a soft reboot does not run.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "32156-32161")

        DocMarkdown(#"""
        `admitSoftRebootKernel`
            (`tarwin-update/Sources/TarwinUpdateAuthority/SoftRebootKernel.swift:89`)
            admits the `kernel` member of the reserved copy with the checks
            of `tarboot`'s `installMeasuredKernel`, in its order: a kernel
            ELF for the running machine with an entry and loader records,
            built for the boot set's train and not expired, needing no CPU
            feature or vector scale the machine lacks, and signed by a signer
            of the class that signed the boot set
            (`PlatformTrainAuthority.kernelImageAdmitted`,
            `PlatformTrainAuthority.swift:225`). Each refusal is a case of
            `SoftRebootKernelRefusal` (`:14`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "32162-32172")

        DocMarkdown(#"""
        `placeSoftRebootKernel` (`:164`) draws the physical base from the
            aligned positions of the layout's kernel space and the virtual
            base from `tarboot`'s `KernelPositions` (the 2^18 positions of
            §7.6), each from its own entropy word, zeroes the range and has
            `tarboot`'s `installKernelImage` stage the segments and apply the
            relative relocations (§7.5). It refuses a boot set other than the
            copy the admission was made in.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "32173-32179")

        DocMarkdown(#"""
        `installedKernelCodeMatches` (`:207`) is the entered kernel's
            check of an installed image: every executable segment at its
            place equals the boot set's kernel file. `acceptSoftReboot`
            takes it with `installedMachine`
            (`SoftRebootArrival.swift:72`, `:109`); without it the check of
            UP-045 (the member's bytes at the kernel's address) is unchanged.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "32180-32185")

        DocMarkdown(#"""
        Nothing allocates, and the benchmark is in the same change
            (`tarwin-update-bench`, `main.swift:1309` to `:1340`: admitted,
            installed, code held to the boot set).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "32186-32188")

        DocMarkdown(#"""
        Run here: `SoftRebootKernelTests` (7 tests passed, one of them
            for each of the three architectures): the placed image equals
            what `tarboot` installs, placement follows the two entropy words,
            and a kernel of another train, architecture or shape, one needing
            a feature the machine lacks, and one signed by another class or
            changed after signing are each refused.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "32189-32194")

        DocMarkdown(#"""
        **Specification corrected (TW-049).** §7.5 had the relative
            relocations "applied by `tarboot`" and §7.6 had `tarboot` choose
            the virtual base and the physical placement; §29.3 has no
            `tarboot`, said "verifies it" of the boot set and named no one
            who admits, relocates or places the kernel image. §7.5, §7.6 and
            steps 2 and 3 of §29.3 now give all of it to the running kernel,
            as UP-047 implements it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "32195-32201")

        DocMarkdown(#"""
        **Gaps that stand.** The three functions have no caller outside
            `SoftRebootKernelTests.swift` and the benchmark. Both
            `SoftRebootPlatform` conformers still place the member's file
            bytes unrelocated and draw no virtual base from
            `KernelPositions`: `HostedSoftRebootPlatform.prepareHandoff`
            (`Sources/TarwinUpdateHosted/HostedSoftReboot.swift:185`, with a
            `kernelVirtual` of its own formula at `:196`) and the QEMU
            probe's old kernel (`tests/SoftRebootProbe/Old.swift:121`); so
            neither soft reboot that runs anywhere admits its kernel image,
            and neither passes `installedMachine` on arrival. `softReboot`
            (`Sources/TarwinUpdate/SoftReboot.swift`) is in a module that
            cannot name `TarwinUpdateAuthority`, so the composition that
            conforms to `SoftRebootPlatform` has to call them, and none
            exists outside those two. UP-047 is a row of
            `tarwin-update/decisions.md` only, not of `docs/decisions.md`
            (UP-045 and UP-046 are in both). No module of `tarwin-update` is
            in the linked kernel's list. The section stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "32202-32218")

        DocMarkdown(#"""
        Folded at 8240 (UP-048, the change of 8166; read, tests run), §29.3
          step 3 with §26.3 (a reboot through firmware is a shutdown in
          order). The two gaps recorded above under UP-041 and UP-044 (a
          failure of parking, placement or the boot block handed over with
          devices quiesced, processes stopped and interrupts masked, and the
          resume left to a caller that did not exist) are closed in the
          sequence itself.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "32220-32226")

        DocMarkdown(#"""
        `softReboot` undoes step 3 in the reverse of its order before it
            returns (`undoStop`,
            `tarwin-update/Sources/TarwinUpdate/SoftReboot.swift:319` to
            `:328`): `releaseSecondaryCPUs`, `unmaskInterrupts`,
            `resumeProcesses`, `resumeDevices`, then `unloadBootSet`. Devices
            come after processes because the DeviceKit manager is a process;
            they are asked even when a process stays stopped. A quiesce that
            fails has stopped nothing else, so only `resumeDevices` is called
            (`:291` to `:295`). A failure before step 3 (measurement, slot
            selection) now also frees the reserved memory (`:278`, `:285`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "32227-32236")

        DocMarkdown(#"""
        The outcome is `fullRebootRequired` when processes and devices
            run again and the new `resetRequired` (`:162`) when one stays
            stopped: the shutdown in order cannot complete and the machine is
            reset as it stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "32237-32240")

        DocMarkdown(#"""
        `SoftRebootDeviceKit.resumeDevices`
            (`Sources/TarwinUpdateDevices/DeviceQuiesce.swift:226`, the former
            `restoreDevices`) after a full quiesce asks the manager to resume
            each device with reason `restart`, a device before those that
            depend on it; a device that does not answer leaves it and its
            dependents stopped and is asked again by the next call.
            `SoftRebootJobStop.resumeProcesses`
            (`Sources/TarwinUpdateProcesses/ProcessStop.swift:73`) thaws the
            root job through the scheduler's `SoftRebootThreadRelease` (`:23`).
            `HostedSoftRebootPlatform` restores the interrupt state its first
            mask found and releases the CPUs it parked
            (`Sources/TarwinUpdateHosted/HostedSoftReboot.swift:185` to `:191`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "32241-32252")

        DocMarkdown(#"""
        Run here: `SoftRebootTests` (11, among them
            `aFailureAfterTheStopUndoesStepThreeInReverse`,
            `aQuiesceThatFailsAsksOnlyTheDevicesBack`,
            `aStopThatCannotBeUndoneAsksForAResetOfTheMachineAsItStands`),
            `DeviceQuiesceTests` (10), `ProcessStopTests` (12) and
            `HostedSoftRebootTests` (6): 39 passed. Not run:
            `tests/SoftRebootProbe`, whose old kernel now parks its second
            processor, releases it and restores interrupts on the three
            instruction sets (`Old.swift:343` to `:349`); it has no processes
            or devices to resume (`:120` to `:127` return true).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "32253-32262")

        DocMarkdown(#"""
        Not in the specification, chosen by UP-048: all of the above.
            §29.3 still names no failure of step 3; open question 33 is
            updated with the choice. Nothing in the specification contradicts
            it, so no text was changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "32263-32266")

        DocMarkdown(#"""
        **Standing.** No source outside `tarwin-update` matches
            `resetRequired` or conforms to `SoftRebootThreadRelease`
            (searched every package): no scheduler gives a stopped thread
            back, and nothing acts on either outcome by starting the shutdown
            of §26.3 or resetting the machine. `softReboot` is still called
            only by the tests and the QEMU probe. UP-047 is now a row of
            `docs/decisions.md` (`:1633` at 8240), as is UP-048 (`:1634`); the
            sentence above that UP-047 is only in `tarwin-update/decisions.md`
            is superseded. The section stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "32267-32275")

        DocMarkdown(#"""
        Folded at 9032 (UP-049, the change of 8698; read), §29.3 step 2
          ("verifies it and its kernel image as `tarboot` does at a boot") and
          step 3 ("installs the new kernel image at a freshly randomized
          virtual base and physical placement"), as TW-049 corrected them. **The gap of
          the UP-047 entry above is closed in the sequence**: "neither soft
          reboot that runs anywhere admits its kernel image" is of before
          8698.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "32277-32283")

        DocMarkdown(#"""
        `SoftRebootPlatform` gained `admitKernelImage(bootSet:train:signed:)`
            (`tarwin-update/Sources/TarwinUpdate/SoftReboot.swift:72`), which
            `softReboot` calls on the copy in reserved memory after the boot
            set's signature, security version and claims were accepted and
            before PCR 12 is extended or anything is stopped (`:307`); a
            refusal unloads the copy and ends as `.aborted(.kernelImage)`
            (`:312`), so nothing was measured and the slot keeps its
            tries. The signature half is the authority's:
            `SoftRebootAuthority` (`:116`) refines `TrainAuthority` with
            `kernelImageSigned` (`:119`), which `PlatformTrainAuthority`
            implements (`Sources/TarwinUpdateAuthority/PlatformTrainAuthority.swift:264`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "32284-32294")

        DocMarkdown(#"""
        Both platforms that run admit and place:
            `HostedSoftRebootPlatform.admitKernelImage`
            (`Sources/TarwinUpdateHosted/HostedSoftReboot.swift:176`) and its
            `prepareHandoff` (`placeSoftRebootKernel`, `:231`, with the
            virtual base that placement drew, `:239`), and the QEMU probe's
            old kernel (`tests/SoftRebootProbe/Old.swift:90`, `:189`), whose
            new kernel is now a position-independent link converted, signed
            and packed by `tarwin-probe-train`. `acceptHostedSoftReboot`
            passes `installedMachine` (`:312`), so the entered kernel holds
            its code to the installation.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "32295-32304")

        DocMarkdown(#"""
        Order, against §29.3: admission comes before step 2's "extends
            PCR 12 with its hash", so an image `tarboot` would refuse is never
            measured. That is the order of the step's sentence; nothing was
            changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "32305-32308")

        DocMarkdown(#"""
        **Gaps that stand.** `softReboot` is still called only by the
            tests, the benchmark and the QEMU probe; no module of
            `tarwin-update` is in the linked kernel's list, and the probe's
            processors' features are "the architecture's baseline as the
            harness states it", since nothing booted its old kernel through
            `tarboot` (UP-049 says so). The section stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "32309-32314")

        DocMarkdown(#"""
        Folded at 9247 (UP-050, the change of 9078; read), §29.2 and §29.3
          ("A full reboot through firmware happens when the train updates
          firmware or `tarboot`"). Until now `fullRebootRequired`,
          `resetRequired`, `.installed(…, .fullReboot)` and `.rebootRequired`
          were outcomes nothing acted on. `switchToInstalledTrain`
          (`tarwin-update/Sources/TarwinUpdate/TrainSwitch.swift:138`) takes
          the installation's outcome and a `TrainSwitchPlatform` (`:26`:
          `SoftRebootPlatform` plus `restartThroughFirmware()` and
          `resetMachine()`) and ends in `entered`, `restarting`, `reset` or
          `stayed` (`:79`). A train whose path is the soft reboot is entered
          by `softReboot`; one that updates firmware or `tarboot`, or one on
          a system without soft reboot, restarts through firmware; a soft
          reboot that ends `fullRebootRequired` restarts through firmware and
          one that ends `resetRequired` is reset; a refused restart resets the
          machine only when the measurement log may describe software that
          does not run (`:121` to `:123`), and otherwise the system stays
          with the train armed.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "32315-32331")

        DocMarkdown(#"""
        Not in the specification, chosen by UP-050: applications are given
            the termination event and budget of §29.3 step 1 before a restart
            through firmware too ("the spec states the save-state step only
            for the soft reboot"); which aborts restart and which leave the
            system running; what a refused restart does. The first is a
            reading the text allows and does not state: §29.3's step 1 is a
            step of the soft reboot, and no sentence says what applications
            are told before a full reboot. It is open question 43. No text
            was changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "32332-32340")

        DocMarkdown(#"""
        **Gaps that stand.** `TrainSwitchPlatform` is conformed to by
            `HostedSoftRebootPlatform`
            (`tarwin-update/Sources/TarwinUpdateHosted/HostedSoftReboot.swift:256`)
            and the tests; `switchToInstalledTrain` is called by the benchmark
            (`Sources/tarwin-update-bench/main.swift:1216`) and the tests and
            by no kernel or service (searched the sources of every package
            and of `tessera/build`): nothing that installs a train on a
            target acts on the outcome. Host evidence only
            (`TrainSwitchTests.swift`, 11 tests). The status stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "79")
            .docAttribute("audit-node-source-lines", "32341-32349")

        DocMarkdown(#"""
        Folded at 9418 (UP-051, the change of 9338; read), §29.1 ("The
          update service downloads a train's boot set and system image
          delta, verifies them"). A download now survives the service's
          restart and a reboot: `TrainDownload.checkpoint(into:)`
          (`tarwin-update/Sources/TarwinUpdate/UpdateService.swift:178`)
          writes a 224-byte record of the progress with the running SHA-256
          of the artifact under way, `advance(…budget:)` ends a step with
          `.interrupted` after a chosen number of bytes, and
          `TrainDownload(staging:resuming:authority:)` continues from a
          record after authenticating the staged manifest again. Neither the
          record nor the staged bytes are trusted: each artifact is held to
          its signed digest, and `stagedBytesRefused` (`:279`) has only what
          `installTrain` refused fetched again. The cost of a continuation
          does not grow with what was downloaded (measured in
          `tarwin-update-bench`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "80")
            .docAttribute("audit-node-source-lines", "32350-32364")

        DocMarkdown(#"""
        Not in the specification, chosen by UP-051: the record, and that
            a continuation is re-judged against the system that runs now (a
            train no longer newer, a slot that changed, a base the inactive
            slot no longer holds). §29.1 says only "downloads". No text was
            changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "81")
            .docAttribute("audit-node-source-lines", "32365-32369")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside the tests and the
            benchmark constructs a download from a record or stores
            one: "The service stores it beside the staging memory, which it
            backs with a file of the data volume" describes a service that
            does not exist as a process (the gaps above). The recovery
            program's download (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/Program.swift:86`)
            starts from nothing each time. UP-051 is a row of
            `tarwin-update/decisions.md` only; §1.4 rule 1 names
            `docs/decisions.md`. `DownloadCheckpointTests` was run here (see
            the header).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "82")
            .docAttribute("audit-node-source-lines", "32370-32379")

        DocMarkdown(#"""
        Folded at 10344 (UP-052, the change of 10277; read, and
          `TrainPublishTests` run here: 14 tests in 15 cases passed), §29.1
          ("A train is published with a boot set for each of the slots A and
          B"; "asks for a train by the root of the snapshot the inactive slot
          holds, takes the train's whole system image when no delta from that
          snapshot is published"). Until now only test fixtures and the
          soft-reboot probe signed a train. `publishTrain`
          (`tarwin-update/Sources/TarwinTrainPublish/TrainPublish.swift:229`,
          hosted) takes the release's system volume, the volumes of earlier
          trains, the two boot sets, the change log, the system-call table
          digest and a manifest of the previous train, and writes into a
          `TrainPublishSink` (`:28`) the objects under the names the device
          side asks for: `BOOT-A.TIR`, `BOOT-B.TIR` and their signatures, and
          per edition `IMAGE-A.TDL`, `IMAGE-B.TDL`, `TRAIN-A.SIG`,
          `TRAIN-B.SIG`, `TRAIN-A.MAN`, `TRAIN-B.MAN`, the whole image at the
          top and a delta from each base under `FROM-<root>/`. The names
          were compared here with `trainObjectName` and the request line of
          `HttpTrainSource` (`Sources/TarwinUpdate/HttpTrainSource.swift:50`
          to `:59`, `:197` to `:209`): they agree, and the boot set of every
          edition is asked for at the prefix. The command is
          `tarwin-train-publish` (`Sources/tarwin-train-publish/main.swift`),
          over `VolumeImageFile` and `TrainDirectory`
          (`TrainPublishFiles.swift:10`, `:59`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "83")
            .docAttribute("audit-node-source-lines", "32380-32402")

        DocMarkdown(#"""
        What it holds a train to before it writes, read at the lines:
            the change log records the train (§33.6, `:234` to `:240`); a
            train with one before it needs that train's manifest (`:247` to
            `:252`); each base is a volume whose every sector past the anchors
            equals the image's (`:278` to `:293`); each boot set, signed,
            authenticates through `PlatformTrainAuthority` for its slot, names
            the image's root and carries a kernel image signed by the same
            signer (`:310` to `:333`); the two sets have one kernel image and
            one security version (`:335`). §29.2's "Each train records whether
            its kernel and LibTessera's system-call table differ from the
            previous train's" is computed from the previous manifest and never
            passed in (`:338` to `:341`), which closes, for the publisher, the
            half of the 2573 gap that asked where the record comes from.
            Manifests are written after their signatures and after everything
            they name (`:440` to `:447`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "84")
            .docAttribute("audit-node-source-lines", "32403-32417")

        DocMarkdown(#"""
        Cost: one pass over each base and one over each edition's
            sectors, two sectors of scratch, nothing held
            (`tarwin-update-bench`, "train publication, whole image and one
            delta", at three image sizes; not run here).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "85")
            .docAttribute("audit-node-source-lines", "32418-32421")

        DocMarkdown(#"""
        **Finding, reproduced here: a publication over an earlier one
            leaves that one's editions, and a device that asks for one is
            refused for good.** `publishTrain` and `TrainDirectory` remove
            nothing: `begin` replaces an object of the same name and no call
            lists or deletes what the directory already holds. A server has
            one prefix (`HttpTrainSource.init(…prefix:…)`, `:86`), so the
            next train is published over the last. When the last publication
            had a delta from a root R and the next has none (R's volume was
            not given as a base), `FROM-R/TRAIN-A.MAN` and its signature stay:
            an authentic manifest of the earlier train that names boot sets
            the new publication replaced. A device whose inactive slot holds R
            asks for that manifest first, accepts it (it is signed, newer than
            what runs, for its slot, with the base it holds), fetches
            `BOOT-<slot>.TIR` at the prefix and ends
            `.refused(.corrupt(.bootSet))`; the download begins the boot set
            again on the next step, with the same end. It never takes the
            whole image, which §29.1 gives it "when no delta from that
            snapshot is published", because a delta from that snapshot is
            still published. Run here with a test added to
            `TrainPublishTests.swift` in the workspace and removed again (not
            pushed): `ReleaseWorld.publish()` with the base, the release's
            boot sets rebuilt with another security version,
            `publish(bases: [])` into the same sink, then
            `update(running: .a, inactive:)` with the base volume. The
            requests were `FROM-<root>/TRAIN-B.MAN`, `TRAIN-B.SIG`, then
            `BOOT-B.TIR`, and the step was
            `refused(corrupt(bootSet))`. The same holds while a publication
            is being written over an earlier one: the boot sets are replaced
            first (`:353` to `:358`) and every manifest of the earlier train
            names the old ones until its own turn. UP-052's "a manifest a
            device can read names objects that are all there" and "safe to
            serve while it is being written without a second staging
            protocol" are therefore true of an empty directory only. The
            test of a second publication
            (`aDirectoryPublishedFromImageFilesServesTheSameObjects`)
            publishes the same train with the same base twice. The cause is
            the layout, in which editions of different trains share one
            name space and the boot sets are outside the edition that names
            them: either a publication removes the editions it does not
            write, manifests first, or each train's objects are under a name
            of the train. Not fixed here (`tarwin-update` is another
            owner's).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "86")
            .docAttribute("audit-node-source-lines", "32422-32463")

        DocMarkdown(#"""
        Not in the specification, chosen by UP-052 and by UP-036, UP-040
            and UP-043 before it: the object names and the directory layout;
            that a base must be an append-only ancestor of the image; that
            `kernelChanged` is true for a train with none before it; the
            order in which objects become visible. §29.1 says "published"
            and no more, so none of these contradicts it. No text was
            changed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "87")
            .docAttribute("audit-node-source-lines", "32464-32470")

        DocMarkdown(#"""
        `firmwareChanged` and `tarbootChanged` are the operator's
            (`--firmware`, `--tarboot`, `main.swift:117`), not computed as
            `kernelChanged` is, and a publication has no object that carries
            firmware or `tarboot`: §29.3's "when the train updates firmware
            or `tarboot`" has a record in the manifest
            (`TrainManifest.swift:134`) and a path (`UpdatePath.swift:71`)
            and nothing that delivers or installs either. A train whose
            `tarboot` changed and whose flag was not given is entered by a
            soft reboot under the old `tarboot`'s measurement.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "88")
            .docAttribute("audit-node-source-lines", "32471-32479")

        DocMarkdown(#"""
        **Gaps that stand.** `publishTrain` is called by its command, the
            benchmark and the tests; no build script, release step or CI job
            names `tarwin-train-publish` (searched `tessera-packages/tarwin`
            and `tessera-packages/tessera`), so no train of this tree has
            been published, and no server exists for a device to ask. The
            signing key reaches the command as a file of three 32-byte seeds
            (`main.swift:86`): where a release key is kept and who may read
            it is stated nowhere (§25.5 names the key and not its custody).
            The device side is unchanged: no process runs the update service
            and no kernel hands it a block device or a network endpoint (the
            entries above). The status stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "89")
            .docAttribute("audit-node-source-lines", "32480-32490")

        DocMarkdown(#"""
        Folded at 11219 (UP-053, the change of 11168; read, the 15
          `UpdateRoundTests` not run here), §29.1, §29.2 and §33.3. What had
          existed as separate download, checkpoint, installation and refusal
          operations is now one service round, `continueTrainUpdate`
          (`tarwin-update/Sources/TarwinUpdate/UpdateRound.swift:117`). It
          advances a `TrainDownload` an interval at a time, stores the bytes
          of the interval before the 224-byte checkpoint that speaks of them,
          resumes through `storedTrainDownload`, installs a complete train and
          activates it when neither kernel nor system-call table changes. A
          damaged artifact is fetched again alone; staged bytes the
          installation finds changed are fetched again; a refusal caused by
          the device keeps the complete staged train for the next round, while
          a refused train is dropped. `TrainDownload.advance` now judges the
          signed manifest against the required-driver inventory before the
          boot set and system image are fetched, so a train blocked by a
          built-in device's driver is refused without downloading those
          artifacts. **Gaps that stand:** the round is still a library
          operation proven by host tests. No system process runs it, no
          production transport or `TrainDownloadStore` is composed, the
          DeviceKit inventory is not connected to a running update service,
          and the publication/server gaps recorded above are unchanged. The
          status stays Mechanism.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "90")
            .docAttribute("audit-node-source-lines", "32492-32513")

        DocMarkdown(#"""
        Folded at 11387 (PN-061, the change of 11368; read, tests not run),
          §30.3 and §30.5 with §29.1. A recovery train download refused because a
          built-in device's required driver falls outside the train's Driver API
          window (`TrainDownloadRefusal.driverBlocks`) is now reported on the
          recovery link as download reason 11, distinct from staging or transport
          damage and naming no artifact; the install-time refusal remains class 4
          code 5. This preserves the wire's total refusal mapping after UP-053.
          The recovery boot set, media driver inventory and real-device gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "91")
            .docAttribute("audit-node-source-lines", "32515-32522")

    }
}
