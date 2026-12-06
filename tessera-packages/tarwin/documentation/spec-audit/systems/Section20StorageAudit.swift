import DocKit

/// Specification audit for §20, Storage. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 24156–24821.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§20 Storage — Partial", path: "tarwin/spec-audit/systems/20-storage")
enum Section20StorageAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 24156–24821. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "24156-24821")
            .docAttribute("audit-source-sha256", "b51d7086b28137d9bfd142de6353bbbb1c24f2d60f359141957cbc3fca1870e3")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17333 (the change of 17333; read, not run), §20.1. The hosted
          zoned-block loopback now exercises restart replay end to end. After the
          original epoch's completion is dropped behind durable media state, a
          replayed sequential write is acknowledged at the same write pointer without
          advancing it twice and preserves both command identity and payload; a
          replayed zone action is byte-exact and the medium's idempotent control
          state accepts it without inventing a repeated operation. This is new host
          evidence for existing restart machinery, not a production zoned-block
          semantic change or physical-media evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "24158-24166")

        DocMarkdown(#"""
        Folded at 16204 (the changes of 16163, 16176, 16190 and 16197; read, not
          run), §20.1 and §20.3. Virtio-block multi-queue establishment reaches the
          MMIO transport; the hosted block driver validates scatter/gather shape,
          direction and disjointness itself, preserves byte order across vector-boundary
          block splits and treats flush on read-only media as a successful no-op. Hosted
          TRFS data images are created at a staging name and published by atomic
          no-replace rename with directory synchronisation, so first-start races and
          interrupted creation cannot expose a partial final image. UFS discard is
          advertised only with provisioning evidence. None is physical-media or
          crash-recovery acceptance evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "24168-24177")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15936, 15991, 15995, 15999, 16000 and 16160;
          read, not run), §20.2 and §20.3. Block-scheduler fuzzing now exercises the
          scheduler as a hostile-input surface, process I/O ceilings project into QoS,
          and TRFS block composition enforces issuer QoS. virtio-blk multi-queue
          composition and the xHCI mass-storage boot transport extend the device path.
          TRFS journal writeback now has mutation epochs and torn power-cut recovery
          oracles over authenticated reads, rewrites and reservation boundaries. The
          block-QoS case-layout normalisations of 16135, 16148 and 16150 are mechanical
          test-tree repairs with no rule change. Host and fixture evidence only; no
          mounted-volume crash or device performance gate is newly accepted.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "24179-24189")

        DocMarkdown(#"""
        Folded at 15879 (the changes of 15788, ST-087, and 15799; read, not
          run), §20.2 and §20.3. Block QoS thread reporting is explicitly one
          mutable atomic snapshot: producing the effective class may first fold
          scheduler accounting or inheritance into the running thread, and the
          class plus job I/O ceiling must come from one moment. Client stamping
          still derives the kernel's class, honors a client request only as a
          lowering, stamps exactly the command submitted, and refuses the
          unauthenticated threadless port boundary (`tarwin-block/qos`). The
          TRFS journal's fork and power-cut matrix now checks that allocation
          after a fork stays behind every previously committed extent even when
          the forked head does not name it, and that a cut while formatting or
          reserving recovers exactly the old complete state or the whole new
          generation, never a partial extent or partial high-water mark
          (`trfs/journal/Tests/TRFSJournalTests/ForkAndFormatPowerCutTests.swift`).
          Host evidence only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "24191-24205")

        DocMarkdown(#"""
        Folded at 15710 (the changes of 15630, 15655, 15690 and 15696; read,
          not run), §20. Block QoS enforcement reaches the kernel-mediated
          completion-port boundary: the class is resolved from the
          authenticated thread report and exactly that stamped command receives
          the scheduler slot and port reservation — a threadless context is not
          an authenticated client boundary and submits nothing
          (`tarwin-block/qos/Sources/TarwinBlockQos/PortSubmission.swift`).
          TarwinArchive resolves ustar hard links inside the archive namespace
          (`trfs/Sources/TarwinArchive/Ustar.swift:168`). The TRFS journal gains
          committed extent I/O and recovery hardening and a crash-consistency
          fuzz target driving the committer against a fault-injecting media
          model (`conformance/fuzz/Sources/JournalFuzz/`). Host tests and fuzz
          evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "24207-24219")

        DocMarkdown(#"""
        Folded at 15604 (the change of 15583; read, not run), §20. The whole
          public block QoS submission path — resolve, stamp, enqueue, dispatch,
          complete — now has its scale benchmark: 160,000 iterations against a
          device whose live scheduler occupancy is held constant, so any growth
          across the run is cost the submission history itself added
          (`tarwin-block/qos/Tests/TarwinBlockQosTests/ScaleBenchmarks.swift`,
          `testQueueSubmissionCostDoesNotGrowWithSubmissionHistory`). This is
          the measurement the performance rule requires of the submission path
          of 15534; host benchmark evidence only, not run here. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "24221-24230")

        DocMarkdown(#"""
        Folded at 15557 (the change of 15534; read, not run), §20. Block QoS
          enforcement reaches queue submission: issued and stamped commands are
          resolved at the submission point itself
          (`tarwin-block/qos/Sources/TarwinBlockQos/Submission.swift:14` to
          `:31`), closing the gap between stamping a command and enqueuing
          another. Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "24232-24237")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15414, 15428 and 15511; read, not
          run), §20. QoS enforcement reaches the command level: the class is
          applied to the whole command in one step so an integration cannot
          stamp one command and submit another
          (`tarwin-block/qos/Sources/TarwinBlockQos/Commands.swift`), the
          kernel-mediated port boundary honoring a client's requested class
          only as a lowering and refusing the threadless case, with scale
          benchmarks. 15428 scales restart recovery with live work in the port
          block queue (`tarwin-block/Sources/TarwinBlock/PortBlockQueue.swift`).
          TarwinFAT now reads FAT12 removable media, twelve-bit entries at
          nibble boundaries (`trfs/Sources/TarwinFAT/Volume.swift:115`). Host
          tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "24239-24250")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15363; read, not run), §20.2. The
          read-only FAT implementation now assembles VFAT long names across a
          whole directory scan, exposes only wire-representable display names,
          performs case-folded Unicode lookup and accepts either long name or
          short alias (`trfs/Sources/TarwinFAT/Volume.swift:381` to `:418`).
          This narrows FAT evidence but remains read-only host/server mechanism
          outside the TRFS namespace, key and block-device composition. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "24252-24259")

        DocMarkdown(#"""
        Folded at 15365 (the change of 15308; read, not run), §20.3. The TRFS
          journal's uncertain durable-write rule and boundary behavior are now
          pinned by malformed-anchor and reservation-boundary tests, and
          `check-embedded.sh` compiles the journal as allocation-free Embedded
          Swift (`trfs/journal/README.md:19` to `:39`; journal sources under
          `trfs/journal/Sources/TRFSJournal`). This strengthens the mechanism
          evidence of round 106 but does not change the missing namespace,
          encryption-key or block-device composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "24261-24268")

        DocMarkdown(#"""
        Folded at 15225 (the changes of 15148, 15152 and 15218; read, not
          run). `trfs/journal` implements the publication substrate of §20.3:
          exact alternating-anchor recovery, append-only committed-sector
          admission, append-flush-durable-anchor ordering, writer fencing after
          uncertain flush or anchor writes, blank-only formatting and deterministic
          power-cut media (`trfs/journal/Sources/TRFSJournal/Committer.swift:11`
          to `:16`, `:41` to `:78`, `:89` to `:171`). It is host-tested including
          scale evidence, but namespace payloads, encryption keys and a kernel
          block-device composition remain outside this layer. `ServerVolume` now
          carries the extended-attribute operations of Appendix A.5: exact get,
          set with scrubbed staging, remove, and list with the whole wire stream
          validated before exposure (`trfs/Sources/TRFS/ServerVolume.swift:326`
          to `:336`, `:549` to `:625`). `tarwin-block/qos` implements §20.2's
          issuer enforcement: a command's class is derived at submission from the
          authenticated effective thread class lowered by the job I/O ceiling,
          with a client's request able only to lower it
          (`tarwin-block/qos/Sources/TarwinBlockQos/Enforcement.swift:4` to `:53`;
          `Issuer.swift:4` to `:46`). This is the correct enforcement boundary,
          but no production `BlockQosThreading` conformer or device-owner
          composition was found outside tests. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "24271-24290")

        DocMarkdown(#"""
        Folded at 14905 (the change of 14767, ST-085; read, not run): the
          A.5 `clone` request names the destination file in `node` and the source
          in `other`, no shares, offset zero — the destination's contents become
          the source's, as a copy the two files may share beneath the server. The
          wire's ring validation treats `clone` like `rename` and `link` in
          carrying a second node; a server whose backing filesystem cannot clone
          answers unsupported and the caller copies, the rule `File.clone` already
          had, and the host-folder server clones by reference with the FICLONE
          ioctl. This is one more row of the file-system call table carried end to
          end; the §20 ring, cache and zoned-device gaps stand. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "24292-24301")

        DocMarkdown(#"""
        Folded at 13808 (the change of 13808; read, not run), §20.3's CPU-AES
          evidence. `trfs/tests/CpuAesGuest/check.sh` now builds and boots an x64
          microvm image beside the existing aarch64 and rv64 images. The guest
          compares the instruction cipher with the portable cipher and mounts the
          encrypted volume each cipher wrote; a missing emulator or one without the
          required instruction evidence fails the check. This broadens the guest
          matrix but remains QEMU/storage-probe evidence, not a composed kernel
          block stack. Not run here. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "24304-24311")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13352, 13378 and 13537; read, not run),
          §20.5. Server-originated change events now reach kernel `Watch` objects:
          a recursive watch of the exact object an event names receives that event,
          other recursive watches are overflown when ancestry cannot be proved, and
          a server overflow overflows every direct and recursive watch of the mount
          (ST-079). Recursive delete on a server volume is a kernel-mediated
          bottom-up walk, bounded at depth 64, with errors truthful after any
          removed prefix (ST-080). The TRFS block-volume guest now has an x64 boot
          path (`trfs/tests/BlockGuest/X64Boot.S`, `check.sh`). These remain host or
          guest-harness evidence; the linked kernel still imports neither `TarwinBlock`
          nor `TRFS`. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "24313-24323")

        DocMarkdown(#"""
        §20.1: operations `tarwin-block/Sources/TarwinBlockWire/Records.swift:7`.
          §20.2: `tarwin-block/Sources/TarwinBlock/Queue.swift:282`, its index
          `QueueIndex.swift`, checked against the rule in
          `tarwin-block/tests/TarwinBlockTests/SchedulerModel.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "24325-24328")

        DocMarkdown(#"""
        §20.3: `trfs/Sources/TRFS/EncryptedVolume.swift:86`, sector encryption
          `XtsSector.swift`; AES-256-XTS with the CPU's AES instructions
          `trfs/Sources/TRFSCpuAes/CpuAesXtsCipher.swift` over
          `trfs/Sources/TRFSAesAsm` (ST-051), compared with the portable cipher on
          x64 in `trfs/tests/TRFSTests/CpuAes.swift` and on aarch64 and rv64 under
          QEMU by `trfs/tests/CpuAesGuest/check.sh`; the kernel volume's path
          through scheduler and ring to
          a driver that receives only ciphertext, with a power cut at every device
          write, `trfs/Sources/TRFSBlock/BlockChannel.swift`,
          `trfs/tests/TRFSBlockTests/BlockVolume.swift`. §20.4: `trfs/Sources/TRFS/ScopedLookup.swift:17`,
          `NodeCapabilities.swift:427`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "24329-24339")

        DocMarkdown(#"""
        TRFS.md index: `trfs/Sources/TRFS/SnapshotIndex.swift`, held equal to the
          record chain in `trfs/tests/TRFSTests/SnapshotIndex.swift`; sector reads
          per operation in `trfs/tests/TRFSTests/IndexScaleBenchmarks.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "24340-24342")

        DocMarkdown(#"""
        §20.5: wire operations, including extended attributes,
          `trfs/Sources/TarwinFsWire/Record.swift:6`, `:22`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "24343-24344")

        DocMarkdown(#"""
        TRFS write path: a file write is one transaction
          (`trfs/Sources/TRFS/SnapshotVolume.swift` `writeRange`, ST-053); namespace
          mutations take borrowed names (ST-054). A writable encrypted volume runs
          without a heap on aarch64 and rv64 under QEMU, on a memory disk, in
          `trfs/tests/CpuAesGuest/Volume.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "24345-24349")

        DocMarkdown(#"""
        A writable encrypted volume on a block device, in a guest (ST-056):
          `sh trfs/tests/BlockGuest/check.sh` boots the volume, `TrfsEncryptedMedia`,
          `TrfsBlockChannel`, `BlockQueue` and the A.4 rings over a virtio-blk disk on
          aarch64 and rv64 in QEMU, three boots on one disk file (format and fill,
          mount and write, mount and check) with the swap extent found again and a
          frame swapped out and in. The driver (`trfs/tests/BlockGuest/Driver.swift`)
          is given ring records and DMA grants only and refuses an address outside
          them; the script searches the disk for the plaintext after every boot, and
          a control boot on `TrfsPlainBlockMedia` proves the search finds it.
          **Gap:** the driver runs in the guest's one address space and is polled; no
          guest runs it as a separate user-space process behind an IOMMU domain, and
          x64 is compiled but not booted.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "24350-24361")

        DocMarkdown(#"""
        Re-read at 2443. §20.1: the operation set is complete in
          `tarwin-block/Sources/TarwinBlockWire/Records.swift:6` (read, write, flush,
          fua, discard, zero, zone, atomic). §20.2: the background share
          `Queue.swift:253` (`backgroundThrottled`); cancel reaches its operation
          through the ID index rather than the slab (sequence 2439). §20.3 rule 1:
          wrapped-key programming is a closure the caller supplies
          (`EncryptedVolume.swift:105` `programWrappedKey`); no storage driver under
          `drivers/` implements a wrapped-key keyslot. §20.5: exFAT, FAT, archive
          and read-only servers `trfs/Sources/{TarwinExFAT,TarwinFAT,TarwinArchive,TarwinReadOnlyFS}`.
          **Gap, §20.5:** no network file-system server.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "24362-24371")

        DocMarkdown(#"""
        At 2448 (ST-053): a positional or scatter/gather file write of any size
          is one transaction published by one anchor (`TrfsVolume.writeRange`,
          `trfs/Sources/TRFS/FileData.swift`, `trfs/tests/TRFSTests/RangeWrite.swift`),
          replacing the page-at-a-time commit of ST-001.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "24372-24375")

        DocMarkdown(#"""
        Swap file (ST-055, §13.7): reserved extents `TrfsVolume.reserveExtent`,
          `openExtent`, `readExtent`, `writeExtent` in
          `trfs/Sources/TRFS/SnapshotVolume.swift` (record and index tag 5,
          `SnapshotIndex.swift`), slots and the join with the swap ledger in
          `trfs/Sources/TRFS/SwapFile.swift`, tests and transfer counts in
          `trfs/tests/TRFSTests/SwapFile.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "24376-24381")

        DocMarkdown(#"""
        Re-read caller by caller at 2557. The rules are present in `tarwin-block`
          and `trfs`; what joins them to threads and to memory is not:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "24382-24383")

        DocMarkdown(#"""
        §20.2 ("queued by the issuing thread's QoS"), closed in the packages
            (ST-058): `IoQos(threadQos:ioCeiling:)`
            (`tarwin-block/Sources/TarwinBlock/Issuer.swift`) is the thread's
            class under the job's `ioRank`; `TrfsBlockLink.issuer()` reports it
            and `TrfsBlockIO` stamps it on each command
            (`trfs/Sources/TRFSBlock/BlockVolume.swift`). `TrfsBlockChannel`
            (`BlockChannel.swift`) keeps the commands of several threads
            outstanding together, so the bypass, throttle and one-in-flight rules
            order kernel I/O. Tests `trfs/tests/TRFSBlockTests/Submitters.swift`,
            `tarwin-block/tests/TarwinBlockTests/Issuer.swift`. **Gap:** no
            device owner implements `issuer()` from a running thread and its
            job; the conformers are the test model, the guest check and the
            profile.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "24384-24396")

        DocMarkdown(#"""
        §20.3 ("Its pager supplies the pages of file memory objects"),
            closed in the package (ST-063): `KernelFileContext.acquireFileMemory`
            and `releaseFileMemory`
            (`trfs/kernel/Sources/TRFSKernel/KernelFileMemoryCalls.swift`) give
            the memory manager's file-backing boundary
            (`tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift:31`) a
            version of a File over its mounted volume from the table
            `KernelFileMemory`, and `KernelFilePageStore` is the `TrfsPageStore`
            that reads and writes those versions through the mount, under
            `TrfsFilePager` (`trfs/Sources/TRFS/FilePager.swift`). File calls
            flush written mappings first and end a version when they change the
            file. Tests `trfs/kernel/Tests/TRFSKernelTests/FileMemoryTests.swift`
            (File calls and faults over one mounted volume),
            `FileMemoryBenchmarkTests.swift` (16 against 65,536 mapped versions).
            **Gaps:** no image composes it: the native `MemoryCallContext`
            conformer (MM-221) forwards file backing to its `MemoryCallMachine`,
            and no machine answers it with `acquireFileMemory`, and no machine implements
            `flushFileMemory` (write-protect, then `TrfsFilePager.flush`) or
            `FileFrames` outside the tests. A write mapping and File calls that
            change the same file are not page-coherent: the mapping keeps the
            version it was made of for pages it has cached, and whole pages are
            last-writer-wins on writeback; every byte written through either
            reaches the file. `withMount` does not nest, so a File call whose
            user buffer is an unfaulted file mapping of the same mount fails its
            copy instead of faulting the page in.
            Folded at 4230 (the change of 4227, ST-062; read, tests not run):
            the pager's page and lease records now index themselves, so a
            fault finds its page through a chain keyed by object and offset, a
            miss with no free slot takes the clean page released longest ago
            (`FilePager.swift:264`, `claim`), a dirty page is never evicted,
            `flush(object:)` (`:395`) visits that object's dirty pages only, and
            `abandon(object:)` (`:412`) drops the dirty pages nobody holds of a
            file version that can no longer be written back. Tests and the
            scale check (256 against 262,144 cached pages):
            `trfs/tests/TRFSTests/FilePagerCache.swift`. The gap is unchanged:
            the pager is constructed by tests and a benchmark only, and
            `abandon(object:)` has no caller outside its test.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "24397-24433")

        DocMarkdown(#"""
        §20.3 ("kernel objects derived through the security service
            (section 25.7)"), closed in the package (ST-057): `TrfsVolumeKey`
            (`trfs/Sources/TRFSKeys/VolumeKey.swift`) builds the media binding
            from a `FilesystemVolumeKey` and expands the cipher schedules inside
            `KernelKeyring.withStoragePair`
            (`tarwin-security/Sources/TarwinSecurity/Keyring.swift:417`), for the
            identity the mount states and no other. Tests
            `trfs/tests/TRFSKeysTests` (a volume keyed in one boot is mounted in
            the next from the same root; another epoch, partition or root does
            not mount it; no plaintext on the disk), `-no-allocations` on three
            targets `trfs/tests/KeysProfile/check.sh`. **Gap:** no image composes
            it; the callers are tests and the profile. See §25.7.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "24434-24445")

        DocMarkdown(#"""
        §20.4: the `Node` and `File` calls end at context protocols without a
            kernel conformer (§10, boundary protocols below).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "24446-24447")

        DocMarkdown(#"""
        The entry the change of 3050 wrote above (§20.2, ST-058) was read
          against its sources at 3525 and stands as written, its gap included:
          `issuer()` is a requirement of `TrfsBlockLink`
          (`trfs/Sources/TRFSBlock/BlockChannel.swift:69`) whose default
          answers nil (`:74`), and its only other implementations are the
          profile compile and the test model
          (`trfs/tests/BlockVolumeProfile/Profile.swift:37`,
          `tests/TRFSBlockTests/Support.swift:116`). So in any composition that
          exists a volume's commands still carry the link's one class, and the
          class of a running thread under its job's `ioRank` reaches the queue
          only in tests. `TRFSBlock` is not in the kernel's module list
          (Overall 4).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "24448-24459")

        DocMarkdown(#"""
        §20.4 at 3707 (ST-059, ST-060, package `trfs/kernel`, module
          `TRFSKernel`; folded at 3717; read, tests and the embedded check not
          run). The native kernel has an owner for the `Node`, `File` and
          `Watch` objects of mounted TRFS volumes: `KernelFileSpace`
          (`trfs/kernel/Sources/TRFSKernel/KernelFileSpace.swift:98`) keeps a
          header in the kernel object space and a record per object (volume,
          mount incarnation, object ID, rights, open mode), `create` (`:298`),
          `publish` (`:359`), `destroy` (`:386`, which releases a File's
          byte-range locks, ends its waiting locks and returns a Watch's
          queue) and `reclaim` (`:451`) after a grace period of the object
          space's read epoch; only the registered `Namespace` resource
          authorizes minting (`authorizesNamespace`, `:250`; §20.4 "the
          Namespace service mints `Node` handles with its `Namespace`
          resource"). Byte-range locks `lock`, `unlock`, `cancelLock` (`:551`,
          `:589`, `:609`); watch events are routed by (volume, mount, node)
          (`post`, `:710`) and a change that could not be routed makes every
          recursive watch of the mount report an overrun (`:736`).
          `KernelMount` (`KernelMount.swift:9`) bundles a volume, its
          `TrfsNamespace` and one operation's working storage. In TRFS,
          `forEachEntry(of:in:from:body:)`
          (`trfs/Sources/TRFS/SnapshotVolume.swift:534`) lists a directory from
          a cursor. **Gaps:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "24461-24482")

        DocMarkdown(#"""
        The calls still end where they did. `NamespaceContext` and
            `FileIoContext`
            (`tarwin-syscall/providers/Sources/TarwinKernelCalls/NamespaceCalls.swift:32`,
            `FileIoCalls.swift:26`) have no conformer in `TRFSKernel` or in any
            kernel source: the first is implemented by the user-trap probe and
            host tests, the second by host tests only (boundary protocols
            below). The module is an object store with locks and event queues;
            nothing in it resolves a name, reads a file or answers a call, so
            "name resolution happens only relative to a `Node`, never escapes
            it" is `TrfsNamespace`'s (`trfs/Sources/TRFS/ScopedLookup.swift`),
            reached through `KernelMount` by no source yet.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "24483-24493")

        DocMarkdown(#"""
        No source outside the package's tests constructs a
            `KernelFileSpace` or a `KernelMount`, and `build-kernel.sh` does
            not list the module (it lists `TRFS` and `TarwinFsWire`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "24494-24496")

        DocMarkdown(#"""
        The cursor of a snapshot answered from the record chain counts
            entries (`SnapshotVolume.swift:540` to `:545`), so resuming walks
            past every entry already returned and a listing read in k calls
            costs k walks; ST-060 states it, and an indexed snapshot resumes
            with one index descent.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "24497-24501")

        DocMarkdown(#"""
        §20.5: no object here stands for a node of a file-system server;
            the record's key is a TRFS volume and object ID.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "24502-24503")

        DocMarkdown(#"""
        The specification named no `Watch` in §20.4 or §20.5 until this
            round, while §31 sends the Namespace row's `Watch` objects to
            §20.4; corrected (TW-040, see Corrections). The implementation
            agrees with the added sentence: a watch is keyed to one node and
            only watches with the `Recursive` mask take a subtree event.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "24504-24508")

        DocMarkdown(#"""
        Folded at 4111 (the change of 3999; read, tests not run), §20.4: the
          first gap above ("The calls still end where they did") is closed in
          the package. `KernelFileContext` conforms to `NamespaceContext`
          (`trfs/kernel/Sources/TRFSKernel/KernelNamespaceCalls.swift:29`) and
          to `FileIoContext` (`KernelFileIoCalls.swift:20`) over
          `KernelCallContext` and a `KernelFileSpace`
          (`KernelFileContext.swift:148`, `:158`), so the name and file calls
          run from a handle to a mounted TRFS volume through `KernelMount` and
          `TrfsNamespace`; `Tests/TRFSKernelTests/FileContextTests.swift` with
          `FileContextBenchmarkTests.swift`. **Gaps that stand:** nothing
          outside `trfs` constructs `KernelFileContext` or `KernelFileSpace`
          (no kernel composition mounts a volume or hands a process a `Node`),
          and the volumes of the tests are in memory, not behind a block
          device's rings.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "24509-24522")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 4484 (last at 2557).
          Nothing in section 20 has become reachable from a kernel: the linked
          kernel's module list
          (`tessera/build/tarwin-kernel/build-kernel.sh:133`, `:134`, `:139`,
          `:140`) compiles `TarwinBlockWire`, `TarwinBlock`, `TarwinFsWire` and
          `TRFS`, and no source of `tessera/build/tarwin-kernel/Sources/TarwinKernel`
          imports any of them; `TRFSBlock`, `TRFSKeys`, `TRFSCpuAes` and
          `TRFSKernel` are not in the list. What is new in this reading:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "24523-24530")

        DocMarkdown(#"""
        §20.1 ("Storage drivers (NVMe, UFS, virtio-blk, USB mass storage)
            register block devices with the kernel through block rings"): the
            four drivers exist and each decodes `BlockRequest` records
            (`drivers/nvme/Sources/NVMeDriver/Controller.swift:166`,
            `drivers/ufs/Sources/UFSDriver/Controller.swift:185`,
            `drivers/usb-storage/Sources/USBMassStorage/BlockService.swift:39`,
            `drivers/virtio/Sources/VirtioBlockService/Service.swift:71`).
            **Gap:** registration is the argument list of `BlockQueue.init`
            (`tarwin-block/Sources/TarwinBlock/Queue.swift:173`: limits, queue
            count, depth); no call, device operation or DeviceKit message
            carries a driver's `BlockLimits` and queue count to the kernel, and
            outside tests a `BlockQueue` is made only inside `PortBlockQueue`
            (`PortBlockQueue.swift:65`), itself made only by the host harness
            `drivers/virtio/Tools/BlockQTest`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "24531-24544")

        DocMarkdown(#"""
        **Gap, §20.1 ("one ring pair per hardware queue", as corrected by
            TW-041):** every driver registers one queue. NVMe requests "a
            single pair" of I/O queues and polls it (`Controller.swift:4`,
            `:138`), UFS is "One polled, serially owned block queue"
            (`Controller.swift:86`), USB mass storage completes on queue 0, and
            the virtio service takes the queue as a parameter while
            `VirtioGuest` negotiates no multi-queue feature (no match for it in
            `drivers/virtio/Sources/VirtioGuest/Block*.swift`). The scheduler's
            per-queue state (`queueCount`, one ready tree per queue) is
            exercised with more than one queue only by its tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "24545-24554")

        DocMarkdown(#"""
        **Gap, §20.1 ("zone operations on zoned devices, and atomic writes
            where the device supports them"):** the operations exist in the
            wire and the scheduler (`BlockOp.zone`, `.atomic`,
            `tarwin-block/Sources/TarwinBlockWire/Records.swift:7`; the limits
            `atomicUnit` and `zoneBlocks`, `:184`), and no driver states either
            limit, so each reports them unsupported: the four `BlockLimits`
            constructions (`NVMeDriver/Controller.swift:130`,
            `UFSDriver/Controller.swift:7`, `USBMassStorage/BlockService.swift:21`,
            `VirtioBlockService/Service.swift:95`) leave both at zero, and no
            driver has a case for either operation. Per driver, of the eight
            operations: NVMe does read, write, flush, forced-unit-access,
            write-zeroes and discard; UFS read, write, flush and
            forced-unit-access where the unit reports it (discard and
            write-zeroes are stated unsupported, `Controller.swift:9`); USB
            mass storage read, write, flush, forced-unit-access and discard;
            virtio-blk read, write, flush, discard and write-zeroes, with
            forced-unit-access stated unsupported (`Service.swift:97`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "24555-24571")

        DocMarkdown(#"""
        §20.1 ("The block layer issues reads, writes, flushes,
            forced-unit-access writes, discards, write-zeroes"), ST-068: the
            one issuer of block commands in a kernel package is `TrfsBlockIO`.
            It issues reads, writes and flushes (`transfer`, `flush`,
            `trfs/Sources/TRFSBlock/BlockVolume.swift`), one forced-unit-access
            write per published anchor on a device that states it
            (`transferDurable`, `:81`; called by `TrfsVolume.publish`,
            `trfs/Sources/TRFS/SnapshotVolume.swift:213`) and discards
            (`discard`, `:96`): of every sector after the anchors at format
            (`SnapshotVolume.swift:228`) and of the swap extent once per boot
            (`TrfsSwapStore.discardAll`, `trfs/Sources/TRFS/SwapFile.swift:48`).
            Held by `testAnAnchorIsOneForcedUnitAccessWriteWhereTheDeviceHasOne`,
            `testFormatAndTheSwapExtentTellTheDeviceWhatIsFree` and
            `testPowerCutWithForcedUnitAccessAnchorsRemountsTheLastAcknowledgedState`
            (`trfs/tests/TRFSBlockTests/BlockVolume.swift`), run at 7683.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "24572-24586")

        DocMarkdown(#"""
        **Gap:** no kernel package issues a write-zeroes; ST-068 (f)
              states why TRFS 1 has no use for one. `discardAll` has no caller
              outside tests, because no kernel image mounts a volume or opens
              its swap extent (the composition gap of this section).
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "24587-24590")

        DocMarkdown(#"""
        Read against its sources at 7724 (tests not run here); it
              stands. `formatBlank` tells the device of every sector after
              the anchors in one command
              (`trfs/Sources/TRFS/SnapshotVolume.swift:228`,
              `TrfsBlockIO.discard`, `trfs/Sources/TRFSBlock/BlockVolume.swift:96`),
              whatever the device's limit on one discard; the result is
              ignored, as an advisory operation's may be. Both encrypted
              media pass a discard through unchanged
              (`trfs/Sources/TRFS/EncryptedVolume.swift:108`, `:173`), so the
              device learns which sectors of an encrypted volume are free;
              neither `TRFS.md` nor ST-068 says whether that is intended. The
              change added to `tessera/roadmap/TRFS.md` that a forced-unit-access
              write of the anchor is its write and flush, that a formatter may
              discard every sector after the anchors, that no sector a
              snapshot names is ever discarded, and that a writable mount may
              discard the swap extent; the code agrees with each.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "24591-24606")

        DocMarkdown(#"""
        §20.2 ("`Background` I/O is throttled to a share of device
            bandwidth that rises when the device is idle and falls when
            foreground I/O is pending"): the share is measured over contended
            work in a bounded window (ST-064). A completed transfer is counted
            (`accountCompletion`, `tarwin-block/Sources/TarwinBlock/Queue.swift:441`)
            only if the other side had scheduled work while it was in flight
            (the stamp taken at issue, `QueueIndex.swift:258`, `:261`), and both
            counters are halved when the counted blocks reach `shareWindow`
            (`Queue.swift:184`, 64 MiB). Held by
            `testCompletionsUnderContentionFeedTheShare`,
            `testBackgroundAloneIsNotHeldAgainstItWhenForegroundReturns`,
            `testForegroundAloneGivesBackgroundNoCredit`,
            `testAnOvershootIsForgottenInBoundedForegroundWork` and
            `testTheWindowDecaysWithoutLosingTheShare`
            (`tests/TarwinBlockTests/Queue.swift:215` to `:310`), and through
            the completion-port path by
            `testPortCompletionsFeedAdaptiveBackgroundThrottle`
            (`tests/TarwinBlockTests/PortBlock.swift`). Before sequence 4868
            the counters were lifetime counts halved only at 2^32 blocks, which
            this audit recorded as a defect. "Foreground" is `UserInitiated`
            and above (`QueueIndex.swift:160`): pending `Default` work does not
            throttle Background, which the specification's sentence leaves
            open.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "24607-24629")

        DocMarkdown(#"""
        §20.2 target ("a `UserInteractive` 4 KiB read waits at most one
            in-flight request per queue behind lower classes"): held by
            `testAtMostOneIssuedLowerClassPrecedesInteractiveRead`
            (`tests/TarwinBlockTests/Queue.swift`) and the rule of
            `SchedulerModel.swift`, on the scheduler alone; no device, so no
            measured wait.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "24630-24635")

        DocMarkdown(#"""
        §20.3 rules 1 to 3: unchanged. `programWrappedKey`
            (`trfs/Sources/TRFS/EncryptedVolume.swift:105`) is still a closure
            no source outside tests supplies, and no driver under `drivers/`
            has a keyslot (no match for a wrapped key or inline encryption in
            any driver source), so rule 2 is the only path that exists and rule
            3 holds because no driver interface takes a key. Outside tests,
            `TrfsEncryptedMedia` is constructed only by the host harness
            (`BlockQTest/NVMeVolume.swift:125`), and `TrfsFilePager`,
            `TrfsVolumeKey`, `TrfsBlockChannel`, `KernelFileSpace`,
            `KernelFileContext` and `KernelMount` by nothing.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "24636-24645")

        DocMarkdown(#"""
        §20.4 ("A `Watch` is made from a `Node` handle under that handle's
            rights and reports changes to that node, or to its subtree where
            the handle allows traversal"): present in the package. A recursive
            mask is refused for a node handle without `Traverse`
            (`trfs/Sources/TRFS/NodeCapabilities.swift:485`) and the watch call
            of the kernel context goes through it
            (`trfs/kernel/Sources/TRFSKernel/KernelNamespaceCalls.swift:399`).
            "no `..` above it, symbolic links resolved inside it": an ascent
            above the starting node and an absolute link target both end the
            walk as an escape (`trfs/Sources/TRFS/ScopedLookup.swift:109`,
            `:134`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "24646-24656")

        DocMarkdown(#"""
        §20.5, the kernel side, not described in this entry before:
            `FsRingSession` (`trfs/Sources/TRFS/FsRingSession.swift:37`) owns a
            volume's A.4 pair and the request-exclusive shares, and
            `MountedRead` and `MountedWrite` (`MountedRead.swift:25`,
            `MountedWrite.swift:15`) carry one positional read or write of an
            open `File` to the server through a private staging share and
            complete it on the caller's port. **Gaps:**
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "24657-24663")

        DocMarkdown(#"""
        Folded here (ST-065, ST-066): the kernel presents a server's
              volume as `Node`, `File` and `Watch` objects. `ServerVolume`
              (`trfs/Sources/TRFS/ServerVolume.swift`) issues `lookup`,
              `getAttributes`, `readLink` (through `MountedLookup`, the
              `ScopedWalk` rule TRFS volumes use), `readDirectory`, `create`,
              `remove`, `rename`, `read`, `write`, `setAttributes`, `sync` and
              `statFileSystem`, one request at a time, granting its two stages
              for that request only and checking every answer;
              `ServerNamespace.swift` applies `TrfsNamespace`'s own rights
              rules before the server is asked; `TRFSKernel` routes the Node,
              File and Watch calls of a handle whose volume is a server's
              (`trfs/kernel/Sources/TRFSKernel/KernelServerCalls.swift`,
              `FileCallMachine.withServer`). Tests:
              `trfs/hosted/trfs-hosted/tests/TRFSHostedTests/ServerVolumeTests.swift`
              (against the host-folder server) and
              `trfs/kernel/Tests/TRFSKernelTests/ServerVolumeCallTests.swift`
              (through the system calls). **Gaps:** the wire removes one name
              and names no parent in a change, so a recursive delete of a
              non-empty directory and `Node.setAttributes` answer unsupported
              on a server volume, and a recursive watch is told to rescan. Folded here (ST-083, run here:
              `WritableFatTests.testRenameModes`,
              `ServerVolumeCallTests.testRenameModesOnAServerVolume` and
              `HostFolderTests.testRenameModes` pass): the wire carries a
              rename's mode in the request's offset, so no-replace, replace
              and exchange are the server's own atomic operations and an
              exchange rename is one request rather than an emulation. Folded
              here (ST-084, run here: `HostFolderTests.testAllocate` and
              `ServerVolumeCallTests.testAllocateOnAServerVolume` pass): the
              wire carries `File.allocate` as one `allocate` request whose
              twelve input bytes are the length and the options, so the
              backing filesystem performs it or answers unsupported. Folded
              here (ST-085, run here: `ServerVolumeCallTests.testCloneOnAServerVolume`
              and `HostFolderTests.testClone` pass): the wire carries
              `File.clone` as one `clone` request naming the destination in
              `node` and the source in `other`, so a backing filesystem that
              can share the copy performs it atomically and one that cannot
              answers the unsupported the caller-copies rule already covers; changes a server
              makes by itself reach no watch (the wire's `watch` operation is
              not asked); the engine is synchronous under the mount's lock (the
              caller waits for the server), where `MountedRead`/`MountedWrite`
              complete a read or write on the port later; the kernel
              composition does not yet supply `withServer` with a mounted
              server.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "24664-24706")

        DocMarkdown(#"""
        Folded here (ST-067): "and caches their data in memory objects".
              A `File` of a server volume carries `Map`;
              `KernelFileContext.acquireFileMemory` gives its mapping a
              `KernelFileMemory` version sized by the server's `getAttributes`,
              and `KernelFilePageStore` (the store behind `TrfsFilePager`) reads
              a faulted page from the server and writes a changed one back,
              never past the server file's end. Tests:
              `trfs/kernel/Tests/TRFSKernelTests/ServerFileMemoryTests.swift`.
              **Gap:** A.5 has no snapshot, so a page an old version had not
              cached shows the server's file as it is at the fault.
              Read against its sources at 7431; it stands
              (`KernelFileMemoryCalls.swift:17`, `acquireFileMemory`; decision
              ST-067 (a) to (e)). Tests not run here.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "24707-24719")

        DocMarkdown(#"""
        No source outside tests constructs an `FsRingSession`
              (`FsChannel` is made at `FsRingSession.swift:50` only).
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "24720-24721")

        DocMarkdown(#"""
        The servers (`TarwinReadOnlyFS/Server.swift:68` to `:117`) answer
              `lookup`, `read`, `readDirectory`, `getAttributes`,
              `statFileSystem`, `readLink`, `flush` and `sync`, refuse every
              change as read-only and answer `watch` and the extended-attribute
              reads as unsupported: archive volumes are read-only, as is the
              eager `ExFatVolume`.
              The host-folder server of `trfs/hosted` was not read. There is
              still no network file-system server.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "24722-24729")

        DocMarkdown(#"""
        FAT removable media can be written since ST-069:
              `trfs/Sources/TarwinFAT/FileSystem.swift` (`FatFileSystem`:
              FAT12, FAT16, FAT32, long names; create, remove, rename, write,
              append, resize, sync, statistics) behind `FatFileServer`
              (`FileServer.swift`, the generic ring loop `FsRequestServer` in
              `TarwinReadOnlyFS/Server.swift`). Tests
              `trfs/tests/FATTests/Writable.swift` (parity with dosfstools and
              mtools, power cut at every device write, through `ServerVolume`)
              and `WritableScale.swift` (16 GiB volume).
              **Gap:** The server is not started by anything: no process
              launcher or media hotplug path mounts a partition with it. A cut
              inside a rename to a new name leaves both names (the format has
              no journal).
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "24730-24742")

        DocMarkdown(#"""
        exFAT removable media can be written since ST-070:
              `trfs/Sources/TarwinExFAT/FileSystem.swift` (`ExFatFileSystem`:
              create, remove, rename, write, append, resize, sync, statistics;
              bitmap and table through bounded caches, streams as runs)
              behind `ExFatFileServer`, whose request handling is the
              `WritableRequestHandler` FAT now shares
              (`TarwinReadOnlyFS/Writable.swift`). Tests
              `trfs/tests/FATTests/ExFatWritable.swift` (parity with
              exfatprogs and the eager reader, random changes against a
              model, through `ServerVolume`), `ExFatWritableDamage.swift`
              (power cut at every device write, damaged metadata) and
              `ExFatWritableScale.swift` (64 GiB volume). Run here on Linux
              with exfatprogs 1.1.3: all pass.
              **Gap:** Not started by anything, as the FAT server. No test
              reads a volume another implementation wrote files to with this
              file system (nothing on the test machines writes exFAT). TexFAT
              and two-table volumes are refused. A cut can leave a chain one
              link longer than its length, or both names of a rename, which
              exfatprogs 1.1.3 reports and does not repair.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "24743-24761")

        DocMarkdown(#"""
        Folded at 11219 (ST-071 and ST-072, the change of 11189; read,
            the guest runs not made here), §20.1 to §20.3 with §34.1. The
            on-target Storage suite now has `storage.power-cut`,
            `storage.encryption` and `storage.qos`
            (`conformance/guest/Sources/GuestCases/Storage.swift:1381` to
            `:1383`, run by `conformance/check-storage-suite-guest.sh`). The
            guest links the kernel's TRFS, sector-encryption, block-client,
            block-scheduler and ring code and puts a model block device behind
            it: stable media, a volatile write cache, flush, forced unit
            access, discard, DMA only through granted spans, an inline
            encryption keyslot, and a power cut that loses the cache or keeps
            an arbitrary part of it plus half of the write in flight. The QoS
            case measures how many lower-class operations a UserInteractive
            read waits behind over one and several hardware queues. ST-071 is
            the correction one of those measurements exposed: the Background
            floor no longer gives a second lower-class request the device lane
            ahead of a UserInitiated-or-better request that has already waited
            behind one. **What the evidence is not:** the device, its power
            cut, its latency and its keyslot are guest-memory models, not real
            media or hardware inline encryption; rv64 uses the scalar AES
            extensions only when the available QEMU models them. The script is
            in no entry of the host-suite registry, and
            `storage.trfs-format-reference` still has no reference
            implementation to compare against (ST-072). No row of §34.1 passes
            by this; it is target evidence for the storage mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "24762-24786")

        DocMarkdown(#"""
        The specification was corrected here: §20.1 said "block rings, one
            per hardware queue" where §19.5 and Appendix A.4 have a ring pair
            (TW-041, see Corrections).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "24787-24789")

        DocMarkdown(#"""
        Folded at 12129 (ST-076, the change of 12026; read, tests not run),
          TRFS's namespace integrity behind §20. The independent read-side
          implementation now rejects a cycle in live directory parent edges:
          because a directory has at most one live parent entry the valid edges
          are a forest, leaf parents are removed once each in linear time, and
          any remainder is damage (`trfs/external-reference/tools/trfs_ref.py:321`
          to `:349`). The reader's README and `TRFSKernel` documentation now
          state the check. **Scope:** this is the second reader agreeing with
          the writer's move-rule invariant, not a running kernel file service;
          the format-reference conformance row and linked-kernel TRFS gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "24791-24800")

        DocMarkdown(#"""
        Folded at 13273 (ST-078, the change of 13273; read, tests not run),
          §20.4/§20.5's `Watch` objects over user-space file-system servers. The
          A.5 `watch` operation is now implemented as an optional volume-wide
          long-poll subscription: minting the first kernel watch arms it lazily
          through `ServerNamespace.watch`
          (`trfs/Sources/TRFS/ServerNamespace.swift:344` to `:374`),
          `ServerVolume` keeps one dedicated writable stage that must not overlap
          the operation stages (`ServerVolume.swift:75` to `:126`), publishes at
          most one root subscription and re-arms it after a batch (`:144` to
          `:185`). `WatchEvent.swift` defines the packed server-event record;
          malformed bytes end the volume, an overflow record asks watches to
          rescan, and an unsupported or empty answer merely ends the optional
          service (`ServerVolume.swift:187` to `:217`). This is a real protocol
          mechanism, not only a parser. **Gaps:** at 13327 only the package's own
          `ServerWatch` fixture passes a watch stage; the kernel-server test mount
          and the other hosted mounts construct `ServerVolume` without one, and no
          non-test `FsServerLink` overrides `watchEvent`/`watchOverflow` to route
          events into kernel Watch queues. No linked kernel or real file-system
          server exercised the subscription. Recursive server-watch ancestry still
          rescans, as ST-078 records. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "24802-24821")

    }
}
