import DocKit

/// Package-owned operator, validation and architecture contract for Tarwin update trains and soft reboot.
///
/// Converted from `tessera-packages/tarwin/tarwin-update/README.md`. The conversion preserves the source prose, tables, links
/// and command blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-update", path: "tarwin/update/operator-contract")
enum UpdateOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Tarwin's update and versioning mechanisms: Tarwin specification §29 (installing
        a train, updates without a kernel change, soft reboot) and §33 (versioning).
        Embedded-Swift compatible: no allocation, no existentials; every collaborator
        is a generic protocol.

        | File | Holds |
        | --- | --- |
        | `Sources/TarwinUpdateVersion/Versioning.swift` | §33: train ordering and `YY.M.W` text, the 52-train boot-block window and admission, the twelve-version Driver API window and blocking-driver report, LibTessera/system-call admission, hypervisor-domain availability, including the four-year direct window of a deprecated declaration and its resolution through the compatibility shim (UP-064). |
        | `Sources/TarwinUpdateVersion/ChangeLog.swift` | §33.6: validator for `TARWIN-CHANGES.md`, refusing bytes that are not text as damage the headings cannot see (UP-072). §33.4: the train window the log gives a train (`changeLogTrainWindow`, UP-039). `TarwinUpdate` re-exports the module. |
        | `Plugins/RunningTrain`, `Sources/tarwin-train-window` | §33.1, §33.4: the build step that generates `runningTrainWindow`, the trains `TARWIN-CHANGES.md` records ending at the train being built, in every build of `TarwinUpdate`; `--print` prints the window for release tooling (UP-039). |
        | `Sources/TarwinUpdate/RunningTrain.swift` | §33.1, §33.4: the train this build is and the admission of the block its kernel was entered with. |
        | `Sources/TarwinUpdate/TrainManifest.swift` | The signed train manifest (`TTRN`). |
        | `Sources/TarwinUpdate/SystemDelta.swift` | The system image delta (`TDLT`): the sectors a train appended to the system volume; reader and writer. |
        | `Sources/TarwinUpdate/SystemVolume.swift` | The slot system volumes on TRFS media: snapshot selection, delta application published by the anchor, and the release-side delta packer. |
        | `Sources/TarwinUpdate/TrainInstall.swift` | §29.1: verify, apply to the inactive slot, arm; a train waiting there unbooted is kept or superseded (UP-035); a whole image replaces what the slot holds, after the slot leaves the boot order and never under a running image (UP-043). |
        | `Sources/TarwinUpdate/EspBootSets.swift` | The slots' boot sets on the EFI system partition as the update's `BootSetStore`: the archive and detached signature at the paths `tarboot` opens, a replacement order that survives a power cut, lost-cluster reclaim. Also `EspTrainSource`, a train carried in `\EFI\TARWIN\TRAIN` of a FAT volume as a `TrainTransport` for recovery (UP-036); such media carry the whole image only (UP-043). |
        | `Sources/TarwinUpdate/UpdateService.swift` | §29.1 and §29.2: the resumable, verified download of a train into staging memory, asked for by the root of the snapshot the inactive slot holds, the whole image when no delta from it is published, a delta with another base refused before it is fetched (UP-043), and install-then-activate for a completed download, superseding a train that waits unbooted and recording a live activation in the `RunningSystem`. `advance(…restoring:)` is the download recovery restores a slot from. A download continues after the service restarted or the device rebooted from a checkpoint stored beside its staging memory, at a cost that does not depend on what was downloaded (`checkpoint(into:)`, `init(staging:resuming:authority:)`, `advance(…budget:)`; staged bytes an installation refused are fetched again, `stagedBytesRefused`, UP-051). An artifact refused as damaged or short is not fetched again blind: the step asks for the manifest and its signature first, so a train the source replaced under the download is taken up instead of failing against the old manifest's digests for every refetch (UP-070). |
        | `Sources/TarwinUpdate/UpdateRound.swift` | §29.1, §33.3: the update service's round (UP-053). `continueTrainUpdate` advances a download an interval at a time, stores what the interval staged and then the record through a `TrainDownloadStore`, installs the completed train and activates it when it changes no kernel, fetches a damaged artifact again alone after the download revalidates the train on its signed manifest (UP-070), and keeps the staged train when the device, not the train, failed the installation. `continueTrainUpdateAndSwitch` composes that round with the lifecycle switch only when installation left a train to enter or reboot into, using the completed download's authenticated manifest (UP-082). `storedTrainDownload` resumes from the stored record after restoring exactly the staged prefix that record covers, not the whole staging file (UP-066). The download refuses a train a built-in device's driver blocks on its signed manifest, before the boot set and image are fetched. |
        | `Sources/TarwinUpdate/DownloadStore.swift` | §29.1: `JournaledTrainDownloadStore`, a power-cut-safe `TrainDownloadStore` over byte storage (UP-054). Staged bytes are copied to the backing and flushed before the record; the record alternates between two block-separated generationed, digested slots, and removal is a generationed tombstone, so a torn newest write leaves the previous record usable. A restart reads back only the staged prefix the record covers (UP-066). |
        | `Sources/TarwinUpdate/HttpTrainSource.swift` | §29.1: a train published by an HTTP/1.1 server as a `TrainTransport`: one range request for each read over a `TrainConnection` the update service supplies, on a kept connection, resumable at any offset (UP-040); the delta from the root the slot holds is under `FROM-<root>/` (UP-043). |
        | `Sources/TarwinUpdateNet` | §29.1: `EndpointTrainConnection`, the update service's `TrainConnection` over a LibTessera TCP endpoint and a private completion port, blocking exactly until each asynchronous endpoint operation completes so caller memory is never copied or released early (UP-056). |
        | `Sources/TarwinUpdateFiles` | §29.1: `FileTrainDownloadBacking`, the byte storage of `JournaledTrainDownloadStore` over one LibTessera File handle and a private completion port: exact positional transfers, an `.all` durability flush, and no copying or early release of caller memory while the kernel operation runs (UP-062). Its node-taking preparation opens the service's download file read/write, holds an exclusive byte-range lock across the journal and staging bytes, grows a short file exactly once without ever truncating a resumable download, and synchronizes that growth before use (UP-069). |
        | `Sources/TarwinUpdate/UpdatePath.swift` | Choice between live activation, soft reboot and full reboot. |
        | `Sources/TarwinUpdateDigest` | SHA-256 and the 256-bit digest value (`Digest.swift`), and §29.2's digest of a system-call table (`CallTable.swift`). `TarwinUpdate` re-exports the module. |
        | `Plugins/CallTableDigest` | §29.2: the build step that generates `runningSystemCallTable`, the digest of this train's table, in every build of `TarwinUpdate` (UP-037). |
        | `Sources/TarwinUpdate/LiveActivation.swift` | §29.2: snapshot table and activation without reboot. |
        | `Sources/TarwinUpdate/SoftReboot.swift` | §29.3: the soft-reboot sequence and its boot information block, with the kernel options and debug-image fact of the new boot set's signed configuration rather than the old kernel's. Step 2 has the platform admit the boot set's kernel image as `tarboot` would, with the authority's answer for its signature (`SoftRebootAuthority`), before anything is measured or stopped (UP-049). A failure after step 3 stopped something undoes the stop in reverse before the reboot through firmware (UP-048). |
        | `Sources/TarwinUpdate/TrainSwitch.swift` | §29: the switch to an installed train. `switchToInstalledTrain` takes what the installation reported and makes the soft reboot, the restart through firmware (after applications saved state) or, when a failed soft reboot left measurements ahead of what runs and the restart in order is refused, the machine reset (UP-050). `TrainSwitchPlatform` adds the two ways through firmware to `SoftRebootPlatform`; the hosted machine conforms in `TarwinUpdateHosted`. |
        | `Sources/TarwinUpdate/SoftRebootMemory.swift` | §29.3 steps 2 and 3: the layout of the memory reserved for soft reboot, the next kernel's memory map and the composed handoff. |
        | `Sources/TarwinUpdate/SoftRebootJump.swift` | §29.3 step 3: the trampoline's arguments per ISA and the x64 identity root it switches to (one PDPT page per 512 GiB across the four-level identity half). |
        | `Sources/TarwinUpdate/TrampolineEntryState.swift` | §29.3 step 3: `SoftRebootTrampolineEntryControl`, the entered kernel's allocation-free proof that the trampoline left control-flow, protection-key, memory-tagging, pointer-masking, supervisor-access, write-enforcement, hardware-virtualization, countdown-timer, time-base and processor-identity, hardware-debug, CET/FRED control-file, trap-vector/interrupt-enable, x64 entry/descriptor and vendor-exact compatibility-SYSCALL/SYSENTER control, x64 fail-closed branch-prediction, x64 exact vector/XSAVE boot control, rv64 behavioral predictor-overwrite, cross-ISA counter-access, aarch64 host mandatory/optional extended stage-one translation composition and statistical-profiling machinery, trace-buffer ownership and branch-record history, x64 performance-counter/Key Locker/user-interrupt activation, dormant supervisor protection-key policy, x64 cache and page-attribute memory-type control, x64 architectural performance-monitor and statistical-profiling state, non-argument integer-register and stale translation state neutral on aarch64, x64 or rv64 (UP-083, UP-084, UP-085, UP-086, UP-087, UP-088, UP-089, UP-090, UP-091, UP-092, UP-093, UP-095, UP-096, UP-097, UP-098, UP-099, UP-100, UP-101, UP-102, UP-103, UP-104, UP-105, UP-106, UP-107, UP-108, UP-109, UP-110, UP-111, UP-112, UP-113, UP-114, UP-115, UP-116, UP-117, UP-118, UP-119, UP-120, UP-121, UP-122, UP-123). |
        | `trampoline/` | The reserved trampoline for aarch64, x64 and rv64, including the x64 upper-half LASS pre-jump helper and self-contained reverse-LA57 mode transition, neutralisation of inherited control-flow-integrity, protection-key, pointer-masking, supervisor-access-control, write-enforcement, hardware-debug, trap-vector/interrupt-enable, x64 entry/descriptor and vendor-exact compatibility-SYSCALL/SYSENTER control, fail-closed branch-prediction and exact vector/XSAVE boot-control state, and rv64 hypervisor-control state and register hygiene, counter-access control state in the live aarch64 host register and its dormant non-host counterpart, aarch64 host mandatory and optional extended stage-one translation roots/control/attributes and permission policy plus statistical-profiling, trace-buffer and branch-record ownership, x64 timestamp and performance-counter access, Key Locker, user-interrupt and dormant protection-key control, x64 cache-control writeback/invalidation and exact PAT memory-type restoration plus architectural performance-monitor/statistical-profiling neutralisation, rv64 supervisor grants, aarch64 prediction restriction/speculative-store-bypass closure and scalable-vector mode/length control, rv64 branch-history and return-stack overwrite, the countdown-timer, timestamp-adjustment and timestamp-auxiliary control state of the kernel being replaced, exact x64 supervisor/lazy extended-state and rv64 floating-point/vector enable boot state, and the routine that copies it to its page. |
        | `Sources/TarwinUpdate/Measurement.swift` | §6.4.3: PCR 11 for a system snapshot and PCR 12 for a soft-reboot boot set, through TarwinBoot's TPM port and event log. |
        | `Sources/TarwinUpdateAuthority` | The platform's `TrainAuthority`: a train's manifest and boot set verified by `tarboot`'s own operations against the installation's enrolled roots (UP-029). Embedded-Swift compatible. |
        | `Sources/TarwinUpdate/RecoveryReinstall.swift` | §6.5 rule 4, §30.3: recovery reinstalls a slot from a train's whole system image (UP-032), repairs one by rewriting only what differs from the train (`repairSlot`), and does either from a completed download (`restoreSlot`, UP-036). |
        | `Sources/TarwinUpdateAuthority/RunningKernel.swift` | §29.2: the kernel digest of a boot set and the running system a kernel reports (UP-031). §29.3: where a boot set holds the kernel image soft reboot places. |
        | `Sources/TarwinUpdateAuthority/SoftRebootKernel.swift` | §29.3 steps 2 and 3: the next kernel image admitted (`admitSoftRebootKernel`: architecture, train, CPU target and its own signature, as `tarboot` admits one) and installed at a fresh physical and virtual base (`placeSoftRebootKernel`), and the entered kernel's check of its installed code (`installedKernelCodeMatches`) (UP-047). |
        | `Sources/TarwinUpdateAuthority/SoftRebootArrival.swift` | §29.3 step 4: `acceptSoftReboot`, what the entered kernel holds its entry to before it trusts it: the block and its train window (§33.4), the boot set in memory against PCR 12's last event and the TPM, and its own image against the boot set's kernel (UP-045). Allocates nothing; the hosted arrival and the QEMU probe's new kernel both call it. |
        | `Sources/TarwinUpdateHosted` | Hosted: §29.3 on the hosted machine. `HostedSoftRebootPlatform` composes the sequence's platform from the hosted architecture port, the reserved-memory layout, a boot-set store and the measurements; `acceptHostedSoftReboot` is what the entered kernel checks first (UP-034). The platform admits the next kernel image in step 2 and installs it relocated at fresh bases in step 3; the entered kernel holds its code to that installation (UP-049). A failed step 3 releases the parked CPUs and restores the interrupt state (UP-048). |
        | `Sources/TarwinUpdateDevices` | §29.3 step 3, "DeviceKit quiesces every device": `SoftRebootDeviceKit` stops every device of the kernel's registry through the power subsystem's restart transition and the DeviceKit manager link, leaves devices running when one will not stop (UP-041), and runs them again, providers first, when the jump is not made (UP-048). Embedded-Swift compatible. |
        | `Sources/TarwinUpdateProcesses` | §29.3 step 3, "the kernel stops every process": `SoftRebootJobStop` freezes the root job of the kernel's job tree, so every thread stops where it would next run user code, and resumes processes through the scheduler when a soft reboot fails after the stop (UP-044, UP-048). Embedded-Swift compatible. |
        | `Sources/TarwinUpdateLive` | §29.2 on TRFS: `LiveSystemImages`, the platform of a live activation over the two slots' volumes. It finds the volume that publishes a snapshot, mounts it by TRFS's system mount, which extends PCR 11 through the kernel's measurement state, serves each mounted snapshot to the processes that run from it, and unmounts one when its last process has left; services restart through the `SystemServiceManager` (UP-046). Embedded-Swift compatible. |
        | `Sources/TarwinUpdateDrivers` | §33.3, §29.1, DeviceKit §19.2.3: `DeviceKitRequiredDrivers` is the DeviceKit manager's report of required drivers as the inventory a train is verified against; it names the package and driver that block a train and gives DeviceKit's list of every blocker (UP-042). For the update service. |
        | `Sources/TarwinTrainSigning` | Hosted: signs a manifest and a boot set with a platform key. §33.6: a manifest is signed only with a change log that records its train (UP-038) and gives the trains it lists (UP-039). |
        | `Sources/TarwinTrainPublish`, `Sources/tarwin-train-publish` | Hosted: §29.1's publication. `publishTrain` signs the boot sets of slots A and B and writes them, the whole system image and a delta from each earlier system volume inside the 52-train window, each with a signed manifest for each slot, under the names a device asks for; it refuses more bases than that window and a train a device would refuse, computes the kernel-change record only from the previous train's authenticated manifest and detached signature (UP-074), and withdraws a publication already in the output before replacing it so no stale signed edition survives (UP-052, UP-057). `VolumeImageFile` and `TrainDirectory` are the image files and the power-cut-ordered output directory of the command (UP-073), whose withdrawal is durable before replacement and never recursively deletes foreign damage or follows a symbolic link at a manifest or edition name (UP-075, UP-076), and which one hosted publisher holds exclusively at a time (UP-077); `FatTrainPublishSink` publishes the same layout directly into `\EFI\TARWIN\TRAIN` on writable FAT recovery or removable media (UP-067), which the command reaches with `--fat-volume` through `MutableVolumeImageFile`'s exact positional writes (UP-068) and exclusive file or device tenancy (UP-078). |
        | `Sources/tarwin-changes-check` | §33.6: the build step that checks `TARWIN-CHANGES.md` for the train being built. |
        | `Sources/TarwinCallTableSource`, `Sources/tarwin-call-table-digest` | Hosted: reads `tarwin-syscall`'s generated call index and writes the source that states its digest (UP-030); the build runs it, and `--print` prints the digest for release tooling. |
        | `Sources/tarwin-update-bench` | Benchmarks; costs are printed per unit at two sizes. |
        | `Sources/tarwin-probe-train` | Hosted: packs and signs the train the soft-reboot probe reboots into (UP-033). |
        | `tests/KernelImageFixture` | Hosted: a kernel image linked by `tarwin-image` and signed with a train signing identity, for the tests and the benchmark of UP-047. |
        | `tests/SoftRebootProbe` | A soft reboot on QEMU's reference machine for each ISA: an old kernel loads a signed boot set, verifies it and its kernel image with the platform authority, measures it, installs the kernel image relocated at fresh bases and enters it, and that kernel (a linked, signed, position-independent kernel image) checks how it was entered, what it was relocated for and whether control-flow, access-control, write-enforcement, pointer-masking, host/virtualization, hardware-debug, trap-vector/interrupt-enable, x64 entry/descriptor, aarch64 speculative-control and integer-register state is neutral (UP-049, UP-083, UP-088, UP-089, UP-090, UP-091, UP-092, UP-095, UP-096, UP-100, UP-101, UP-105, UP-108, UP-109, UP-113, UP-114, UP-115, UP-116); before that it parks the other processor and releases it again (UP-048). |

        Integration points with other kernel packages are the protocols in
        `TrainInstall.swift`, `LiveActivation.swift`, `SoftReboot.swift`,
        `UpdateService.swift` (`TrainTransport`) and `TarwinUpdateLive`
        (`SystemServiceManager`). `TarwinUpdateNet` implements `TrainConnection` over
        LibTessera stream endpoints; `TarwinUpdateFiles` implements the download store's
        byte backing over a LibTessera file.
        `UpdateMeasurements` satisfies `SoftRebootPlatform.extendPCR12` and the measure
        step of `LiveActivationPlatform.mountMeasured` (TRFS's system mount) over
        TarwinBoot's `TpmPort`; slot state uses TarwinBoot's `ProtectedSlotStore`.
        `SectorMedia` has the member shapes of TRFS's `TrfsMedia`, so a block device
        that serves a TRFS volume serves `TrfsSlotVolumes` with an empty conformance;
        the tests run installation against the real `TrfsVolume`.
        Choices where the specification is silent are in [`decisions.md`](decisions.md).

        ```
        nice -n 10 swift test -j 2 --filter TarwinUpdateTests
        nice -n 10 swift run -j 2 -c release tarwin-update-bench
        nice -n 10 swift run -j 2 tarwin-changes-check 26.11.1
        nice -n 10 swift run -j 2 tarwin-call-table-digest --print
        nice -n 10 swift run -j 2 tarwin-train-window --print
        nice -n 10 swift run -j 2 tarwin-train-publish --output <directory> --system <image> ...
        nice -n 10 sh ./check-embedded.sh
        ```

        The kernel modules also compile freestanding for the three reference ISAs as
        Embedded Swift with `-no-allocations` and the ISA code-model flags of the
        soft-reboot probe: `check-embedded.sh` compiles `TarwinUpdate`,
        `TarwinUpdateAuthority`, `TarwinUpdateDevices`, `TarwinUpdateProcesses` and
        `TarwinUpdateLive` in dependency order, with `TarwinUpdate` compiling the
        same generated system-call table digest and train-window sources as a
        SwiftPM build. `tests/SoftRebootProbe/build.sh` compiles the soft-reboot
        half this way into a linked kernel on each ISA.

        `tests/SoftRebootProbe/run.sh [aarch64] [x64] [rv64]` builds both kernels as
        kernel code and runs the soft reboot under QEMU (needs `clang`, `ld.lld`
        and the QEMU system emulators on `PATH`). Its kernel image, boot set and
        manifest are signed by `tarwin-probe-train` and verified on the machine by
        `PlatformTrainAuthority` (UP-033, UP-049). It records and validates the
        control state the trampoline leaves through the shared UP-083/UP-084/UP-085/
        UP-086/UP-087/UP-088/UP-089/UP-090/UP-091/UP-092/UP-093/UP-095/UP-096/UP-097/
        UP-098/UP-099/UP-100/UP-101/UP-102/UP-103/UP-104/UP-105/UP-109/UP-113/UP-114/
        UP-115/UP-116/UP-117/UP-118/UP-119/UP-120/UP-121/UP-122/UP-123 predicates. On aarch64 that evidence covers
        PAN and GCS where implemented, BT0/EPAN/MTE controls, all ten PAC-key words,
        MDSCR controls, MDCR_EL2, both OS debug locks, every implemented indexed
        breakpoint/watchpoint control and address word (with absent or unusable
        implementation counts failing closed), exact streaming-vector control polarity,
        hypervisor translation/trap/time-offset control, mandatory and optional host
        translation composition, statistical-profiling, trace-buffer and branch-record ownership, counter access,
        prediction restrictions, speculative-store-bypass closure and active
        performance-monitor state. x64 evidence covers CET/FRED/LASS/LAM_SUP/PKS/PKE/
        SMEP/SMAP/UMIP/FSGSBASE/PCIDE/PGE/LA57, CR0.WP/CD/NW, exact IA32_PAT
        memory-type composition, RFLAGS.AC, a control-bit-free replacement CR3, the sixteen CET/FRED control, event-stack and shadow-stack
        words, hardware-debug addresses and writable control bits, entry/descriptor
        state, stationary branch prediction, vector/XSAVE composition, timestamp and
        performance-counter access, Key Locker, user interrupts, protection-key
        policy and active performance-monitor/PEBS/IBS neutralisation. rv64 evidence covers `senvcfg` PMM/LPE/SSE, `sstatus.SUM`, exact
        hypervisor-control baselines, counter access, trap control and
        retired-instruction proof that the bounded branch-history and return-stack
        overwrite loops executed under `-icount`. Its rv64 old kernel clears the eager
        FS/VS boot fields and its x64 old kernel arms supervisor-XSAVE and lazy-XFD
        residue where the machine has them before jumping; the x64 kernel enters
        five-level paging where the machine implements LA57, so the probe exercises
        the reverse transition of UP-094.
        Its TPM and slot variable are models in machine memory and its interval ends
        when the new kernel has accepted the handoff (UP-022).
        """#)

        // tarwin-operator-conversion-source-end
    }
}
