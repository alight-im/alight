import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/nvme/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "NVMe block driver", path: "tarwin/drivers/nvme/operator-contract")
enum TarwinDriversNvmeOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Regular Swift user-space driver for PCI NVM Express (class 01/08/02).
        Start with a cold, exclusively assigned controller and five distinct, pinned 4 KiB
        DMA pages. Bootstrap validates CAP and the BAR doorbell extent, starts the admin
        queue, identifies the controller and active namespaces, and creates the polled
        NVM I/O queue pairs below. Only the selected namespace is registered. Metadata,
        protection information and non-512–4096-byte LBA formats are not supported.

        One block ring pair per hardware queue (Tarwin.md 20.1) is one I/O queue pair
        each: wire queue 0 is queue identifier 1, and further pairs the composition
        supplies pages for are identifiers 2 and upward in order, at most 64 in all.
        The Number of Queues feature requests exactly the supplied count; a controller
        granting fewer is created with only what it granted and never more than was
        requested, whatever its answer claims. Each pair is created completion queue
        before submission queue, in identifier order, and owns its private
        device-readable PRP list pool: two queues complete independently, so no list
        page is ever shared across pairs. Device-wide vector and transfer ceilings
        use the smallest pool of a pair actually established, so a request admitted
        under them is within every hardware queue's list capacity; larger pools add
        concurrency on their own queue. A record's queue word names its hardware
        queue; a queue the composition never established is refused before anything
        is written. Completions are polled per queue and carry the wire queue they
        completed on. A single-queue composition is byte-for-byte the composition
        the driver has always made: one pair, requests naming any other queue
        refused. Terminal evidence in any queue (a malformed completion or a
        timeout) still ends the whole controller: the queues share one device epoch
        and one reset boundary.

        Submit snapshots of Tarwin A.4 block records. Read, write, FUA write, atomic
        write and flush are supported; FUA sets the command bit and is never downgraded
        to a write. NVMe has no distinct atomic-write opcode: an atomic request is a
        write whose exact aligned length the namespace guarantees to write atomically.
        Controller AWUPF is the cross-namespace power-fail floor and remains valid
        even across namespace atomic boundaries. When NSABP is set, nonzero zero-based
        NAWUPF may raise that floor; zero NAWUPF means the controller value. A larger
        namespace unit is exposed only when the exact aligned length can never straddle
        its power-fail boundary: it must divide both the boundary size and offset
        phase. Malformed or incompatible namespace values fall back to the controller
        floor, clamped to the media size. A request of any other length or alignment
        is refused before its vector grant is read.
        Write Zeroes is enabled by the Identify Controller ONCS Write Zeroes bit,
        or by a nonzero WZSL hard limit when that bit is clear. It takes no data grant
        and leaves Deallocate clear. Without NVM command-set-specific limits, one
        4 KiB controller page per command is the conservative ceiling; a nonzero WZSL
        raises that ceiling by its power-of-two minimum-controller-page units, capped
        by the command's 16-bit logical-block count. Write Zeroes is not bounded by
        MDTS because it carries no data.
        Discard uses a single Dataset Management range with the Deallocate attribute,
        not Write Zeroes. It requires ONCS Dataset Management and a private
        device-readable page. The descriptor holds a block count, not a zero-based
        count. No client buffer is mapped. Cap each request at `maxDiscardBlocks`:
        the smaller of the reported single-range and total limits, or one block when
        the optional NVM-specific Identify limits are unavailable. Read-only media
        and out-of-bounds requests are refused before queue publication.
        A namespace whose packed identification descriptors report the zoned command
        set publishes `zoneBlocks` from the selected LBA format's ZNS Identify entry.
        The driver validates that exact geometry, including a final short zone, and
        translates Tarwin close/finish/open/reset actions to single-zone Zone
        Management Send commands with Select All clear. Missing or malformed
        command-set evidence, unsupported command sets, nonzero zone operation
        characteristics, zero/non-power-of-two zone sizes and zones larger than the
        namespace are binding failures rather than guesses. Ordinary pre-1.3 NVM
        controllers that do not implement namespace descriptors remain bindable when
        the controller does not advertise command-set-indexed namespaces.
        One- and two-page transfers use direct PRPs. For larger requests, supply
        private device-readable PRP list pages at startup. One list page holds 512
        data-page entries. A larger transfer chains list pages: the last entry of
        every non-final page is the next list page's address, so a chain of two
        pages carries 1,023 data entries, three carry 1,534 and so on. Each
        outstanding command owns its whole chain until its validated completion,
        even after the controller has fetched the submission. DSM descriptors share
        that pool and lifetime. A pool without enough free pages for the whole
        chain returns busy without touching another command's descriptor or list.
        The first address may have a dword-aligned offset; discontiguous grants meet
        only at page boundaries. The driver enforces Identify Controller's MDTS,
        the command's 16-bit logical-block count and the largest power-of-two
        4 KiB-page count the smallest per-queue pool can represent: 8 KiB without
        lists, 2 MiB with one list page and 4 MiB with two. Split larger requests
        above this layer. Admin and I/O queues use 64-byte submissions,
        16-byte completions and 2–64 entries. Completion is keyed by CID, not FIFO
        order; phase, reported submission head and queue ID are checked before giving
        the block layer a completion. A malformed completion quarantines the queue.

        The transport supplies coherent, ordered MMIO/DMA access and a monotonic
        clock. Each I/O command carries the `commandTimeoutNs` startup argument
        (five seconds by default), measured from its doorbell publication on the
        transport's clock. Admission first takes and validates every completion the
        device has already made visible, buffering it in CQ order for the client, so
        an unpolled completion is never mistaken for a timeout. Completion evidence
        then wins a bounded poll's race with an expiring deadline; when no completion
        is visible and any live command has reached its deadline, the queue enters
        terminal timeout. Admissions stop; once validated completions already buffered
        have drained, later polls only repeat the timeout and no operation touches the
        controller again. DeviceKit must
        retain the slot, domain, queue pages and all authorized buffer grants through
        completion; validation must exclude physical aliases of private pages, not
        just IOVA overlap. Stop admitting requests on removal or timeout. A timeout is
        not evidence that DMA stopped; release pins only after a successful
        controller/domain drain. Clean shutdown requires an empty queue. No native
        DeviceKit launch, physical storage or power-loss durability claim.

        Run `swift test` here. On macOS with QEMU installed, the independent disk-model
        check runs from this directory:

        ```sh
        swift run -c release --package-path ../virtio/Tools/BlockQTest BlockQTest "$(command -v qemu-system-x86_64)" --nvme
        swift run -c release --package-path ../virtio/Tools/BlockQTest BlockQTest "$(command -v qemu-system-x86_64)" --nvme-vtd
        swift run -c release --package-path ../virtio/Tools/BlockQTest BlockQTest "$(command -v qemu-system-x86_64)" --nvme-discard
        swift run -c release --package-path ../virtio/Tools/BlockQTest BlockQTest "$(command -v qemu-system-x86_64)" --nvme-mq
        ```

        The host discovers q35's NVMe function and its active namespace, sends a 12 KiB
        FUA write through four pages in three data grants, zeroes three interior blocks,
        flushes and reads back through A.4 block rings and the client port. It checks
        both DMA guards and every backing-file byte. The VT-d variant binds the
        enumerated NVMe requester to a private domain before enabling bus mastering.
        The queues, Identify buffer, PRP list and four data pages use non-identity
        IOVAs. Write consumes read-only data grants; after completion and invalidation,
        read reuses the same addresses with write-only grants onto different frames.
        The retired frames retain their sentinel. This is a q35 model with ATS off,
        not a booted Tarwin driver or evidence of physical isolation.

        The discard fixture enables backend unmap and checks QEMU's own trace: the
        controller decoded one translated descriptor for exactly eight blocks at LBA
        64. It checks the client completion and every backing byte outside that range.
        Discard is a hint; the test does not require discarded blocks to read as zero
        or establish physical flash reclamation.

        The multi-queue fixture composes a second I/O queue pair with its own private
        PRP list page, publishes writes through both per-hardware-queue A.4 ring pairs
        before polling either completion queue, then reads both sectors back through
        the same lanes. Each completion must carry its own wire queue into its own
        reply ring. A device-wide flush submitted on queue zero completes through
        that lane, then every backing byte outside the two written sectors is checked
        unchanged. It is device-model evidence for queue creation, routing and
        independent completion under QEMU, not a booted Tarwin driver or physical
        parallelism proof.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
