import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/virtio/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "virtio guest driver", path: "tarwin/drivers/virtio/operator-contract")
enum TarwinDriversVirtioOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Modern PCI and MMIO negotiation, split queue handling, baseline network and block drivers, single-port console and entropy byte streams, 2D virtio-gpu scanout, and the virtio-input event/status queue core. DMA and configuration accessors come from DeviceKit. Hosted user-space library (regular Swift). Run `swift test` on macOS.
        """#)

        DocText("QEMU block and network protocol checks").docHeading(1).tocID("qemu-block-and-network-protocol-checks")

        DocMarkdown(#"""
        From this package on macOS:

        ```sh
        for isa in aarch64 x86_64 riscv64; do
          swift run -c release --package-path Tools/BlockQTest BlockQTest "$(command -v qemu-system-$isa)" || exit 1
        done
        ```

        The check creates its own 1 MiB scratch disk, discovers modern virtio-blk over MMIO on Arm/RISC-V `virt` and over PCI on x86-64 `q35`, negotiates VERSION_1 and ACCESS_PLATFORM and drives the Swift split queue against QEMU. The Mac-hosted block scheduler publishes each request on an A.4 ring. The Swift guest service validates the vector grant, drives the virtio device, and returns a completion through a second ring to the scheduler. It writes a sector from disjoint 193- and 319-byte DMA buffers, flushes, reads it back to those buffers and verifies their adjacent guard bytes, then zeroes three previously nonzero sectors, discards eight aligned sectors, and flushes again. The driver reads the capacity and feature-dependent range limits from one generation-consistent config snapshot; both range commands use a private 16-byte record and complete on the client port. The test checks every backing byte after QEMU exits, except for the discarded range whose contents are unspecified. Two modern virtio-net NICs on a private in-process QEMU hub exchange a frame; the check verifies both used-ring completions, the entire Ethernet frame and the adjacent receive-buffer byte. The hub has no host uplink. The test process and Swift driver code execute on the Mac. QTest controls synthetic RAM and device registers: this is an independent device model test, **not** a booted Tarwin driver or an IOMMU/physical-device test.

        The service snapshots each vector record once under a pinned read-only list grant. Read/write chains retain the exact segments in order; they never infer a contiguous transfer from the first address. Negotiated SEG_MAX and SIZE_MAX, a driver bound of 128 data descriptors, queue size, access directions, request length and disjoint ranges gate submission. Without SEG_MAX the service accepts one vector. Physical alias exclusion and the lifetime of the underlying pins remain the DMA provider's responsibility.

        Multi-queue network evidence and steering are negotiation, configuration and control-plane decision logic (DV-137). CTRL_VQ and MQ enter the feature mask together, the mask stripping MQ when an offer lacks the control queue it depends on; `NetConfiguration.queuePairs` is the validated `max_virtqueue_pairs` of the same generation-consistent snapshot, exactly one without the feature. `NetQueuePairSteering` carries the specification's exact ordering: one pair in force at negotiation, one outstanding VIRTIO_NET_CTRL_MQ_VQ_PAIRS_SET command at a time, the transmit-queue limit following the command once it is placed rather than waiting for the acknowledgement, a refusal changing nothing and malformed completion evidence breaking the device closed. `submitNetControlPairsSet` publishes the exact three-part control chain and its completion admits exactly the one acknowledgement byte. Configurable RSS is negotiated independently of automatic-steering MQ but still requires CTRL_VQ (DV-139): the snapshot validates the specification's minimum key and indirection-table capacities and carries the supported hash mask, `netRssCommandBytes` admits only a power-of-two in-capacity table of enabled receive queues with supported hashes and an in-range transmit count, and `submitNetControlRssConfig` publishes the exact three-part command. Encoding is benchmarked linear in indirection-table size. The composition boundary is `NetMultiQueue` (DV-141): the exact §5.1.2 queue interleaving, the validated choice of how many of the exposed pairs to use (never more than the device maximum, never above the 32-pair tracking ceiling, more than one only with a control queue), and the configure-before-enable ordering — activation is impossible until every chosen pair's receive and transmit virtqueues and the control queue are individually recorded configured, a placement the plan never permitted opens no transmit queues, and a queue outside the chosen set is never open. The PCI transport establishment is `establishPciNetQueues`: every chosen pair in ascending order, receive before transmit, then the control queue at its exact §5.1.2 index of twice the device maximum, each queue's memory published and its MSI-X vector bound before the queue is enabled, the first failure ending the pass with no later queue touched. The MMIO establishment is `establishMmioNetQueues`: the same queue order and failure boundary over the modern MMIO transport, which has no MSI-X binding and whose later notification is the virtqueue number written to the transport's one queue-notify register. `VirtioNetMultiQueue` is the service composition above it: Tarwin's per-hardware-queue ring pairs map onto the established queues by the record's queue word and direction, receive postings admit once the pair's receive virtqueue is established while transmit admission follows the steering in force, and an acknowledged RSS configuration's `max_tx_vq` caps transmit admission from its acknowledgement — never its placement. One control command of either kind is outstanding at a time, malformed evidence in any lane or control completion closes the whole device, and a reset restart replaces every lane under the newer epoch with the plan back at its negotiated shape, so re-establishment is required before any submission. The `--net-tap` QTest variant replaces the in-process hub with private frame-preserving socket pairs supplied to QEMU as tap-fd backends, one fd per NIC. Foundation cannot pass those descriptors to a child on Darwin, so the harness uses an explicitly scoped posix_spawn launch that retains only the backend descriptors; it forwards frames between the two NICs whenever QTest waits and otherwise runs the same used-ring, exact-frame and sentinel checks. QEMU 11.1's software Ethernet backends emit only the ten-byte legacy portion of the modern receive header and leave the specification-required single-buffer `num_buffers` value zero. Because mergeable receive buffers are not negotiated, that count is redundant with the required one-descriptor receive shape: the production completion path accepts zero or one for real-device compatibility and still rejects a count above one, while every other header field, used length, frame byte and sentinel remains exact. macOS QEMU cannot use tap-fd multiqueue backend queues because its BSD tap enable/disable operations always fail and the virtio-net model asserts while detaching inactive pairs, so the multi-queue device-model fixture requires a non-tap multiqueue backend.

        Receive filtering is the network-interface family's exact semantics over virtio's best-effort hardware filtering. VIRTIO_NET_F_CTRL_RX enters the feature mask with the same control-queue dependency as multi-queue and RSS; CTRL_VLAN and CTRL_RX_EXTRA are never negotiated — a negotiated VLAN table starts empty and would drop every tagged frame the stack handles in software, and no family filter state needs the extra suppression modes. `virtioNetRxFilterTarget` translates one `NetworkReceiveFilter` into the exact device state: promiscuous is the mode bit, nil multicast evidence is all-multicast receive, any other list is all-multicast off with the exact group table, the unicast table empty because the device passes the configured station address by the specification's own drop rule. `NetRxFilterCommand` validates the table command's driver requirements at construction — non-multicast entries first, group entries second — so a malformed program is unrepresentable. `NetRxFilterSteering` carries the lane's exact ordering: tables are programmed before the modes that consult them so admission never narrows before the replacement evidence exists, one command is outstanding at a time across filtering, activation and RSS on the one control queue, effects enter the in-force state only from acknowledgements, a device refusal abandons the program with the divergence visible in `converged` rather than hidden or retried blind, malformed completion evidence breaks the device composition closed, and a reset restart returns the lane to the specification's reset state. Without CTRL_RX the driver MUST NOT issue the commands, so the composition accepts filter targets as a no-op: exact admission is software-only through `NetworkReceiveFilter.accepts` on the receive path, and hardware programming was never more than an admission optimization.

        Multi-queue block evidence is part of the same configuration snapshot (DV-136): with VIRTIO_BLK_F_MQ negotiated, `BlockConfiguration.queueCount` is the device's exact `num_queues` read inside the consistent generation, a zero count refuses the snapshot as malformed, and without the feature the bytes at that position are never read and the device has exactly one queue. `BlockMultiQueue` is the composition's validated queue plan: the driver chooses how many exposed queues to use — never more than the count and never above the 32-queue composition ceiling — and no queue opens until every chosen virtqueue has individually been recorded configured. `VirtioBlockMultiQueue` owns one `VirtioBlockReplayQueue` per chosen hardware queue, routes each kernel request only to the virtqueue its ring record names, closes the whole device on malformed evidence in any queue, and after reset requires re-establishment before deterministic queue-order replay; new work is refused behind replay on every queue. The PCI transport establishment is `establishPciBlockQueues`: the chosen queues in hardware queue order, each one's memory published and its MSI-X vector bound before it is enabled, the plan's establishment evidence recorded only for a queue the device accepted completely and the pass stopping at the first failure. `setupPciQueue`'s vector binding writes `queue_msix_vector` after the memory publication and before the enable write, refusing the 0xFFFF unassigned sentinel and any device whose readback drops the write. `establishMmioBlockQueues` is the same establishment over the modern MMIO transport: hardware queue order, all six memory address writes before each queue-ready write, and the pass stopping at the first failure. The `--block-mq` QTest variant connects that composition to Tarwin's per-hardware-queue A.4 ring pairs under QEMU: a two-queue device carries writes on both lanes before either doorbell, each lane's completion returns only through its own reply ring, the reads then verify both guarded data buffers, a queue-zero flush completes there, and every backing byte outside the two written sectors is checked unchanged.

        The hosted block QTest also checks each operation's terminal LibTessera I/O packet (kind, key, status and byte count), its waiter notification and the release of its port reference. It does not emulate CPU interrupt entry or IOMMU invalidation.

        On q35, add `--intx` to test the interrupt path. The first disk completion identifies its asserted IOAPIC input in an otherwise idle fixture. Subsequent requests wait for that input rather than polling the disk first. The host checks remote IRR, masks the line, writes the IOAPIC v0x20 directed EOI and receives a Device notification. After the virtio ISR read lowers the input, Interrupt.complete rearms it using the driver's Signal handle. This checks device/controller registers and port backpressure, not LAPIC interrupt entry, MSI remapping, physical latency or a Tarwin boot.

        On the Arm and RISC-V models the harness reads QEMU's generated DTB for the configured device topology, enumerates enabled virtio MMIO transports and probes those windows only; there is no board-specific scan address or stride fallback. On q35 the hosted PCI setup still stands in for firmware.
        """#)

        DocText("Network configuration").docHeading(2).tocID("network-configuration")

        DocMarkdown(#"""
        The network checks negotiate MAC, STATUS, MTU, CSUM, GUEST_CSUM, GUEST_TSO4,
        GUEST_TSO6, GUEST_ECN, GUEST_USO4, GUEST_USO6, HOST_TSO4, HOST_TSO6, HOST_ECN,
        HOST_USO and GUEST_HDRLEN, snapshot the configuration across the generation
        counter, and require a live link with the configured 1500-byte MTU. A short
        config, invalid MAC or continually changing generation is not used. Receive
        NEEDS_CSUM/DATA_VALID reports are translated into Tarwin ring
        checksum-validation metadata. When any guest TSO or USO feature is negotiated
        the driver posts 65,550-byte single receive buffers; the exact modern header's
        `num_buffers` is constrained to the single-buffer shape (zero only for
        QEMU compatibility, one for the specification-correct report, anything larger
        rejected), while GSO type, ECN bit and nonzero `gso_size` are validated
        against the negotiated feature word. A single-buffer TCPv4/TCPv6 completion
        becomes Tarwin's checksum+TCP-segmentation+receive-coalescing report with that MSS.
        UDP_L4 is one virtio type for both families, so the completion path parses the
        received frame's exact Ethernet/IP/UDP layout before accepting it: only the
        negotiated USO family in the fixed IPv4/IPv6 header shape Tarwin can re-head,
        NEEDS_CSUM, nonzero `gso_size`, no ECN bit and one buffer become Tarwin's UDP-segmentation report with that payload segment size.
        UFO, mergeable buffers and RSC_EXT evidence remain protocol errors. `hdr_len`
        is carried but never trusted as layout: virtio permits it to be wrong, so
        Tarwin's network stack parses and validates the train bytes themselves.
        Unsupported undefined virtio flag bits are ignored as the specification
        requires. A
        transmit checksum request is accepted only for an unfragmented IPv4 or
        IPv6 TCP/UDP frame whose transport checksum placement can be derived exactly;
        802.1Q/provider tags move that placement by their exact bytes, and IPv6
        hop-by-hop, routing, destination-options, mobility, HIP, Shim6 and AH headers
        are walked by their own length rules. Fragmented, encrypted, unknown or
        truncated chains refuse the offload rather than guessing. Even when the
        placement is exact, NEEDS_CSUM is published only after the fixed header bytes
        prove Tarwin's partial-checksum contract: the frame ends exactly at the IP
        packet, the IPv4 header checksum verifies, a UDP length is exact, and the
        transport checksum field is the folded pseudo-header seed virtio finishes.
        The virtio header carries NEEDS_CSUM, csum_start and csum_offset. Header bytes
        are read through
        the frame's logical contiguous or scatter/gather layout in bounded chunks, so
        deriving placement never starts by copying the whole packet.

        A Tarwin TCP-segmentation transmit request is accepted only after that same
        header evidence proves one whole TCPv4 or TCPv6 superframe, its pseudo-header
        seed, a nonzero MSS smaller than the TCP payload, and the matching negotiated
        host TSO feature. The virtio header then carries NEEDS_CSUM, the exact
        hdr_len through the TCP header (including Ethernet and extension headers),
        gso_size and TCPV4/TCPV6. The ECN bit follows TCP CWR and is emitted only when
        HOST_ECN was negotiated. A UDP-segmentation request is accepted under the same
        whole-superframe and seed evidence when HOST_USO was negotiated; it emits
        UDP_L4 with the exact header length through the UDP header, and the single
        virtio feature covers both IP families. UFO remains unimplemented. Unsupported transmit offload bits are rejected rather
        than silently dropped. Feature negotiation preserves device-specific bits in
        0...23 and 50...63 while never acknowledging transport/reserved bits 24...49,
        and dependent net features are masked against the concrete offer. This is the
        single-pair path: no RSS, VLAN insertion or removal, guest boot or hardware
        throughput claim.

        Tarwin network-ring scatter/gather transmit records are now translated without
        copies (DV-072). The vector list is authoritative: a scatter record has no
        contiguous fallback address, the pinned list is read once, every nonzero
        vector is direction-checked as device-readable, the byte sum must equal the
        frame exactly, and the virtio descriptor chain preserves vector order behind
        the driver-owned header. Checksum placement is gathered across fragment
        boundaries. Receive postings remain contiguous because mergeable receive
        buffers are not negotiated. Validation is linear in the frame's vector count;
        the suite includes 512-vector maximum-frame scatter, maximum-frame TCP/UDP-segmentation and maximum-frame USO-completion benchmarks.
        """#)

        DocText("Transparent restart ordering").docHeading(2).tocID("transparent-restart-ordering")

        DocMarkdown(#"""
        `VirtioBlockReplayQueue` and `VirtioNetRestartQueue` implement the driver-side ordering core of Tarwin.md section 19.6 (DV-049, DV-051). After the kernel has quiesced interrupts, revoked mappings, drained DMA and reset the device, the block owner retires the old split ring into exact monotonic publication-cookie order and republishes only requests whose terminal completion was never accepted; replay is resumable at a cookie frontier and new block submissions are refused behind it. Network uses the exact ordering evidence differently: the network interface owns packet pins, keeps not-yet-published transmit work, treats already published transmit work as in-flight loss after the old-domain drain, and reclaims receive postings. `VirtioNetRestartQueue` therefore never republishes old frames. It stops old-epoch admission, exposes the surviving publication-order inventory nondestructively for pin/drain reconciliation, and installs an empty replacement ring only under the newer epoch. Malformed ring or completion evidence breaks either owner closed without forgetting pins. The block suite includes deterministic section-34 restart-under-load fault injection: 512 mixed submissions, out-of-order completions and repeated teardown/replay cycles prove exact live-order preservation and refusal of younger writes behind replay. Device reset orchestration, network recovery, pin reclamation and the section 19.6 restart-time budgets remain kernel/integration evidence.
        """#)

        DocText("Fenced virtio-gpu 2D scanout").docHeading(2).tocID("fenced-virtio-gpu-2d-scanout")

        DocMarkdown(#"""
        Run the same three binaries with `--gpu`. The regular-Swift driver queries the
        display, creates one B8G8R8X8 resource, attaches a single device-readable
        backing grant, transfers its pixels, binds the scanout and flushes. The
        control-queue owner must serialize the resource and retain its pages. Only
        an exact-size response with the expected type and fence advances the state.
        The QTest harness verifies the independent QMP PPM capture against all 3,072
        expected RGB pixels, then disables the head, detaches backing and destroys
        the resource. No 3D, Venus, Ember, MosaicDisplay, vblank timing, or physical
        GPU fence is exercised.
        """#)

        DocText("q35 VT-d disk remap and invalidation").docHeading(2).tocID("q35-vt-d-disk-remap-and-invalidation")

        DocMarkdown(#"""
            swift run -c release --package-path Tools/BlockQTest BlockQTest "$(command -v qemu-system-x86_64)" --vtd

        A separate q35 run adds the Intel IOMMU model (legacy translation, no ATS). The hosted Swift backend installs a requester context for the disk only, with a random non-identity IOVA interval. The controller reads a pinned data page for the write. Before completing the client request the backend detaches that page and waits for hardware-model IOTLB invalidation with read/write draining. The disk read maps a different page at the same IOVA with device-write permission. The test checks the readback, every byte of the retired page's sentinel, the fault status, and context/IOTLB teardown before releasing the requester. This is QTest against an independent IOMMU and virtio model, **not** physical VT-d or a Tarwin guest boot.

        The two-NIC check now generates IPv4/UDP with the kernel network package. The interface posts RX and paced TX on separate A.4 channels; the virtio user-driver adapter checks the queue, epoch, maximum frame and direction-specific DMA grant before creating descriptors. The independent second NIC returns the actual frame, which must pass checksum and endpoint matching and fill a registered client receive with exactly the payload. The test leaves an adjacent sentinel intact. This path has no network access outside QEMU.

        The packet originates from a hosted Endpoint.sendTo on an unconnected UDP handle. Its authorized, checksummed output crosses the isolated NICs and completes Endpoint.receiveFrom on the destination: the fixture checks the sender address and port, two noncontiguous payload spans, guard bytes and both Net completions.

        In the translated q35 run, the host harness reads the model's ACPI files via fw_cfg before enabling translation. Since no BIOS runs in qtest, it applies the model's firmware-linker checksum command for DMAR. It resolves the enumerated disk requester against that table and independently checks the register page against the private q35 aperture. This exercises model firmware data, not a Tarwin ACPI boot.

        For independent next-hop interoperability, repeat the three-ISA command above with `--neighbors`. One virtio NIC on QEMU's restricted user backend solicits an IPv6 router, learns its prefix, completes DAD, then sends an ARP request and an IPv6 Neighbor Solicitation (from the assigned address) to its local libslirp gateways. Both replies must validate and populate the scoped cache. No host networking, forwarding or guest boot is required.

        Use `--vtd-xts` instead of `--vtd` to route the translated sector through TRFS XTS staging. Only public-vector ciphertext crosses the QTest memory boundary. Both the transferred and persisted sector must match the IEEE P1619 AES-256-XTS data-unit-255 vector, the retired page sentinel must survive, and decryption may begin only after the model IOTLB drain. CommonCrypto supplies the host AES primitive; the kernel-facing XTS transfer does not import it.
        """#)

        DocText("Guest console and random-input queues").docHeading(2).tocID("guest-console-and-random-input-queues")

        DocMarkdown(#"""
        `ByteStreamQueue` serves queue 0 (console RX or entropy) or queue 1 (console TX) in a serialized user-space driver. Negotiate the isolated modern split-ring transport; this console implements exactly port zero, so MULTIPORT is never acknowledged. The device-level console evidence is `Console.swift` (DV-140): `virtioConsoleDeviceBits` is the negotiation mask (SIZE and EMERG_WR only), `ConsoleConfiguration.snapshot` reads the cols/rows dimensions generation-consistently and only when SIZE was negotiated, and `ConsoleEmergencyWriter` owns the emergency-write register — one byte per 32-bit store at configuration offset 8, ordered, retried at a refused store — for output when the queue machinery is absent, broken or stopped. Publish only dedicated direction-limited grants prepared by the caller. Each queue bounds one outstanding span to 64 KiB, latches its completion or removal and refuses another request until synchronous retirement. Only the used input prefix is valid; a failed or malformed queue is stopped until it is rebuilt, and a pending console write is never replayed. Treat virtual RNG input as untrusted mixer input with zero entropy credit, not a key source or proof of unpredictability.

        Repeat the three-ISA QTest command with `--byte-streams`. A private local pipe carries exact binary console input and output; an independent virtio-rng device returns thirteen known bytes into a larger grant, leaving the tail untouched. All files are disposable test fixtures. These checks do not boot a kernel, deliver a physical interrupt, verify IOMMU isolation for these devices or demonstrate native CSPRNG integration.

        For TCP stream interoperability repeat the three-model command with `--tcp-receive`. The fixture opens a connection only to a restricted libslirp guestfwd service backed by a private binary pipe. The Tarwin active TCP connection produces the handshake, recovers three exact input chunks, retransmits a deliberately dropped outbound binary segment and gets its FIN acknowledged. It checks the timestamp/scale offers, reports the independent peer’s choices and verifies matching fallback or negotiated data options. The fixture supplies a route, ISS, timestamp offset and clock; it runs on the Mac, not in a booted guest.

        For the opposite direction, run the same three-model command with `--tcp-listen`. A mode-0700 directory holds a Unix-domain socket forwarded only to the test listener. The Mac-hosted listener processes the independent SYN and final ACK. A pending Endpoint.accept installs the connection handle, fills the peer address and posts Net completion. Endpoint.receive uses that handle to scatter the client's bytes across two buffers. Endpoint.send gathers and corks the reply from two source spans. Endpoint.shutdown(Write) uncorks it and orders FIN after the bytes. The test checks all three completions, both payloads, receive sentinels, the peer's acknowledgement of FIN and the client's EOF. No external NIC, host TCP port or booted guest is used.
        """#)

        DocText("virtio-input queues and configuration").docHeading(2).tocID("virtio-input-queues-and-configuration")

        DocMarkdown(#"""
        `Input.swift` is the queue, initialization and configuration core of
        virtio-input (device 18): serialized select/subsel union reads with exact byte
        counts for typed shapes (`ids` 8 bytes, `absinfo` 20 bytes), explicit UTF-8
        validation for the name and serial strings, and exact absence/malformed-evidence
        separation. Device initialization inventories identity, property bits and the
        complete evdev event-type space 0...0x1f; bits use evdev little-endian bit
        order, empty event bitmaps are unsupported, and every advertised EV_ABS axis is
        described in ascending order by a mandatory exact ABS_INFO record. A bitmap
        axis above the u8 ABS_INFO subselection range, absent axis metadata, malformed
        strings or wrong typed sizes fail the whole inventory closed. The queue core
        submits whole-8-byte-record buffers on both queues, clamps completion decode to
        the buffer length with trailing partial records dropped, and uses
        drain-before-release retirement as in the byte streams. Multiple independently
        pinned buffers may be live on one queue and may complete out of order; exact
        cookies keep their DMA lifetimes separate. Used-ring entries are untrusted even
        when no buffer is currently live: an out-of-range or unowned descriptor head
        poisons the queue at its interrupt-time position, while a head legitimately
        reused by a newer submission remains that newer buffer's valid completion
        (DV-067). A repeated or otherwise impossible completion breaks the queue closed
        without forgetting the remaining pins. A status buffer grants no writable
        bytes; because QEMU's input device model uses its completion length as a
        consumed-byte count, that count is discarded rather than interpreted as input
        or allowed to poison the interoperable reverse-direction path. The meaning of
        event types and codes belongs to the input subsystem; this driver never
        interprets them.

        The package runs a deterministic 512-iteration DeviceKit device-response fuzz
        campaign over those queues. Mutated scripts choose submission timing, completion
        order, over-length write claims, impossible descriptor heads, duplicate heads,
        drain failure and reset positions; the oracle requires exact pin ownership,
        drain-before-release behavior and fail-closed poisoning. This is portable CI
        fuzzing evidence, not continuous watchdog-protected deployment coverage.
        `BlockQTest --input` additionally runs the configuration inventory and both
        queue directions against QEMU's independent virtio-keyboard model: QMP injects
        one KEY_A press and release into pinned device-writable event buffers, while a
        whole LED record crosses the reverse-direction status queue. MosaicDisplay
        integration is not claimed here.
        """#)

        DocText("virtio-balloon page ownership").docHeading(2).tocID("virtio-balloon-page-ownership")

        DocMarkdown(#"""
        `Balloon.swift` implements the traditional memory balloon's driver-side page
        ledger (device 5): physical addresses are validated as exact 4 KiB virtio PFNs,
        encoded as little-endian output arrays, and tracked through inflate, ballooned
        and deflate ownership. Duplicate, unaligned, overflowing, unknown or still-busy
        pages are rejected before publication; a failed atomic queue publication rolls
        the ledger back. Inflate acknowledgement is exact-operation evidence and is
        required before deflation. With MUST_TELL_HOST a deflating page remains
        unusable until its exact deflate acknowledgement; without it the page becomes
        usable at publication as the virtio specification permits. `actual` changes
        only on acknowledgement and outstanding inflates count against the UInt32 wire
        ceiling before submission.

        The same ledger implements the ownership half of free-page reporting
        (VIRTIO_BALLOON_F_PAGE_REPORTING, DV-073). Reporting is admitted only when the
        feature was negotiated; reports carry full guest physical page addresses rather
        than the traditional queue's UInt32 PFN wire form, never overlap ballooned or
        otherwise busy pages, and remain unusable until the exact report operation is
        acknowledged. A failed atomic publication rolls every page back.

        Page-poison ownership is explicit as well. A poisoned report is admitted only
        with a caller-supplied preparation callback for every page before the report
        reaches the queue; without the feature, reported pages are treated as
        uninitialized memory after acknowledgement. An acknowledged deflated page is
        not reusable until its exact poison write succeeds, while a
        no-MUST_TELL_HOST deflate accepts that write in its exact outstanding
        operation because virtio permits early reuse. Validation is indexed by page
        and benchmarked flat beside a 4,096-page unrelated balloon population.

        Free-page hinting ownership (VIRTIO_BALLOON_F_FREE_PAGE_HINT, DV-074) is also
        in the ledger. A non-reserved `free_page_hint_cmd_id` starts exactly one
        round; the first committed page batch carries the four-byte little-endian
        command output, continuation batches carry input pages only because the
        active command already heads the stream, and completion emits a separate
        four-byte STOP output. Pages are validated before publication; while hinted
        they are withheld from guest reuse and from balloon/report overlap. Ownership
        and command-publication state roll back together if atomic queue publication
        fails. STOP invalidates the round without releasing memory; DONE releases all
        remaining hinted pages, in submission order, as uninitialized free memory. A
        memory manager under pressure may release one hinted page before DONE, but only
        through a successful caller-owned whole-page initialization write; failure
        leaves the exact page hinted. Early release and DONE use a linked
        insertion-ordered hinted-page index rather than scanning unrelated balloon
        ownership or already released history, both with benchmark evidence beside a
        4,096-page population.

        The split-ring publication and DMA pinning of report/hint pages, the poison
        memory writes themselves, configuration `num_pages` policy, statistics and
        the memory manager's page selection remain integration obligations; no QTest
        or reset-interaction evidence is claimed for this ledger yet.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
