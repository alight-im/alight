import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/ufs/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "UFS block driver", path: "tarwin/drivers/ufs/operator-contract")
enum TarwinDriversUfsOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Regular Swift driver for a cold, exclusively assigned UFSHCI 4.x controller
        with legacy single-doorbell support. After DME link startup, NOP and device
        initialization, REPORT LUNS on the well-known reporting unit discovers
        standard LUs. Only complete, unique peripheral addresses consistent with the
        device descriptor's LU count reach the selection callback. The driver stops
        the idle controller if selection is declined or unlisted. It checks the
        selected unit descriptor against SCSI
        READ CAPACITY(16). It rejects a disabled or empty LU, protection information,
        disagreeing capacities and block sizes outside 512–4096 bytes.

        One A.4 queue is served by the controller's legacy transfer-request slots.
        The composition supplies one private 4 KiB command page for each slot it
        wants to use, up to the smaller of 32 and the CAP slot count; with only the
        original one command page it remains a one-slot controller. Every request's
        task tag is its slot number, as legacy slot-mode hardware requires. Slots
        carry independent descriptors and complete independently, so ordinary reads,
        writes, discards and zeroing commands may be outstanding together and their
        completions are keyed by request identifier rather than submission order. A
        nonzero logical-unit queue depth narrower than the slot count narrows the
        usable slots. SCSI simple tasks provide no durability ordering between those parallel
        commands, so flush is conservative and exact: SYNCHRONIZE CACHE(10) is
        admitted only when every earlier command has been polled complete, and no
        later command is admitted until that flush completes. READ/WRITE(10) or (16)
        is chosen by LBA and length. MODE SENSE(10) determines FUA support and
        augments the unit's write protection. FUA sets the SCSI write command's FUA bit; flush uses
        SYNCHRONIZE CACHE(10) with IMMED clear. Discard is advertised only when READ
        CAPACITY(16) reports LBPME and the INQUIRY Block Limits VPD page (0xB0)
        reports nonzero UNMAP maxima; an INQUIRY the target does not implement
        (illegal request) means neither provisioning nor WRITE SAME is advertised,
        while a successful answer naming another page is malformed device evidence
        that quarantines startup. One
        UNMAP(10) command carries one block descriptor of at most
        `maxDiscardBlocks` (the reported maximum LBA count); its 24-byte parameter
        list is written into the private control slice of the command page before
        publication, never a client buffer, and the anchor bit stays clear. Split
        larger requests above this layer. A nonzero Block Limits maximum WRITE SAME
        length is a block-zeroing cap named `maxZeroBlocks`. Zero reports no bound,
        not a refusal, so support then requires explicit evidence: the Logical Block
        Provisioning page's WRITE SAME(16) bit when logical-block provisioning is
        present, otherwise REPORT SUPPORTED OPERATION CODES for opcode 0x93. Such an
        unbounded command uses the interoperable fallback cap of 65,535 blocks. One
        WRITE SAME(16) command sets NDOB, so the device writes zero logical blocks
        with no data-out transfer or client DMA at all. Zoned and atomic commands
        are not advertised. Up to 32 nonoverlapping, dword-aligned segments
        of up to 256 KiB fit in the private PRD table. Epoch, range, directional grants
        and exact byte count are checked before ringing the doorbell. A residual
        transfer cannot produce a successful block completion.

        The caller supplies distinct, pinned 4 KiB DMA pages — one transfer-list
        page and one command page per legacy slot the composition uses — and the
        mapped BAR. It must serialize calls, prevent physical aliases of the
        private pages and hold every grant until completion or a positive
        controller reset and domain drain. A normal discovery or command rejection
        stops the idle controller before returning.
        If ownership is uncertain (malformed reply, fault, timeout or failed
        stop), startup throws `UFSStartupQuarantine`: retain the controller and its
        grants for platform recovery, not immediate reuse.
        A malformed reply, device failure or timeout does not release active grants.
        Stop is refused until every pending block completion has been polled.
        MCQ, inline crypto, native driver launch, interrupt delivery, PHY power
        management and recovery after a fatal fault are not implemented here.

        Run `swift test` here. The QEMU check runs on macOS:

        ```sh
        swift run -c release --package-path ../virtio/Tools/BlockQTest BlockQTest "$(command -v qemu-system-x86_64)" --ufs
        ```

        The host-side driver discovers two LUs on q35, selects one and checks its
        geometry. The fixture tests ordinary and FUA writes through three DMA
        segments, flush, readback, guard bytes and four client port completions. It
        then publishes independent write and FUA commands on two legacy slots before
        the first poll, checks both keyed completions and compares the entire backing
        file and the untouched second disk after shutdown.

        Replace `--ufs` with `--ufs-provisioning` to enable backend unmap and trace
        QEMU's SCSI disk model. The fixture requires bounded UNMAP and WRITE SAME
        support at startup, issues one-block WRITE SAME(16) zeroing with NDOB and a
        two-block UNMAP whose parameter list never leaves the driver's private
        command page, compares both exact command-page byte strings and matches both
        decoded SCSI command traces. The WRITE SAME trace must have transfer length
        zero, proving the NDOB command carried no data-out. QEMU 11.1's scsi-hd model decodes that command but completes the
        zero-length emulation path without writing media, so the fixture does not
        claim backend zeroing there. Because discard is a hint, backing bytes inside
        the unmapped range are not interpreted; every byte outside it is checked
        against the original or deliberately written contents.

        Replace `--ufs` with `--ufs-vtd` for q35's VT-d model. Before enabling bus
        mastering, the harness binds the UFS requester from PCI enumeration to a
        private domain identified through firmware DMAR. The controller uses
        non-identity addresses for its transfer-list and two command pages; data
        pages have directional permissions for one command only. Every data mapping
        is drained before its DMA ownership is released. The read reuses the write
        IOVAs with different frames and verifies the retired frames stay untouched.
        ATS is off. Neither mode boots Tarwin, simulates power loss or tests a
        physical flash controller.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
