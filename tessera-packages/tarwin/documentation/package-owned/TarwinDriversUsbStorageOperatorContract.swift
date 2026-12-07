import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/usb-storage/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "USB mass storage", path: "tarwin/drivers/usb-storage/operator-contract")
enum TarwinDriversUsbStorageOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Regular Swift user-space driver for a directly attached, full-speed USB Mass
        Storage interface (SCSI Transparent Command Set, Bulk-Only Transport).
        `UHCIStorageBus` drives a single root port on a cold PCI UHCI function.
        DeviceKit must first claim the function exclusively, disable firmware legacy
        ownership, grant its register window, and pin three distinct physical pages in
        its isolated domain. Use a device-readable frame list and bidirectional
        schedule and bounce pages. Bus mastering is enabled only after translation is
        active. Do not compose this with an identity-DMA fallback.

        The bus resets and enables the port, reads the device and configuration
        descriptors, assigns an address and selects the first configuration and
        specified interface's alternate zero. Transfers are polled, one full-speed
        packet at a time. The driver checks port state, TD status and byte count, and
        waits for HCHalted before reusing its descriptors. On timeout, disconnect or
        controller error it stops submitting. Only the domain owner can retire pins
        after stopping DMA and draining the IOMMU. A failed halt is not a drain.
        Stopping before cold-controller acceptance never writes its registers; an
        absent function or controller fault is not accepted as a halt acknowledgement.
        Hubs, low/high/super speed UHCI scheduling and multi-device enumeration are
        outside this legacy bus driver.

        `XHCIStoragePipes` carries the same Bulk-Only transport through the xHCI USB
        core (`../usb`) for boot and early storage. It uses the core's waited-for
        control and bulk transfers on one serialized caller, preserves stall prefixes
        and endpoint-halt recovery, and maps removal of the slot to a detached
        transport.

        `UsbRingStoragePipes` carries the same transport over a `UsbDevice` ring
        session (`../usb`, `UsbDeviceRing`): the form a mass-storage driver in its
        own process uses, with the USB host in its process and every byte crossing
        the session's transfer region. The SCSI command contract is serialized, so
        the transport submits one request and waits for its completion through the
        caller-provided pump (`UsbRingStoragePump`): in a driver process the pump
        tells the host the ring has news and parks the worker on the session's
        signal, in a test it turns the controller and the ring host. Completions
        are matched by tag, so a late answer to a transfer the transport already
        gave up on is dropped rather than taken for the next command's; a removal
        completion detaches the transport, and a host that stops servicing the
        session ends the wait in the transport's time limit rather than blocking
        the worker forever.

        `UsbRingUASTransport` carries USB Attached SCSI over the same `UsbDevice`
        ring session form as `UsbRingStoragePipes`. Status, command and data
        information units have fixed lanes in the transfer region; completions are
        matched by transport-owned tags so a late answer after cancellation cannot be
        taken for the next command. At SuperSpeed the transport enables streams on
        the status and data pipes and posts tagged data before the command; at USB 2
        speeds it waits for READ_READY or WRITE_READY. Recovery cancels the pipes and
        waits for the transfers' own completions before reusing the region, because
        only those completions prove the host has finished writing into it, then
        clears halted endpoints and performs a UAS logical-unit reset.

        `XHCIUASTransport` carries the same serialized SCSI command contract over USB
        Attached SCSI (mass-storage subclass 6, protocol 0x62). `UASInterface` reads
        pipe-usage descriptors from the raw configuration and requires separate bulk
        command, status, data-in and data-out pipes with the directions the UAS
        specification assigns. The transport queues a status transfer before the
        command IU, validates tags and status information units, preserves the sense
        bytes a status IU carries for media-change and unit-attention decisions, and
        never replays an ambiguous write. At SuperSpeed it enables matching xHCI stream
        sets on the status and data pipes, uses the command tag as the stream and posts
        the tagged data transfer before the command; at USB 2 speeds the same
        serialized contract uses stream zero and honors READ_READY and WRITE_READY
        before moving data rather than assuming Bulk-Only's fixed phase order.
        Transport recovery cancels
        the active pipes, performs a UAS logical-unit reset and clears endpoint halts;
        failure of that recovery detaches the transport. REPORT LUNS discovers the
        target's units once, and each served unit is addressed through a logical-unit
        channel sharing the one synchronous boot transport — endpoint state, stream
        inventory, tags and recovery included — so the SCSI contract stays serialized
        exactly as it does for LUN zero. Concurrent multi-command queueing remains
        outside this boot transport.

        `USBMassStorageUnits` scans the logical units of a multi-LUN interface —
        a card reader, a composite stick with a CD-ROM emulation unit — once when
        the interface is claimed. Bulk-Only discovery is GET MAX LUN: every unit
        from zero to the maximum is probed. UAS discovery is REPORT LUNS: every
        reported unit is probed and gaps below the highest report are absent. A
        probed unit is asked for its INQUIRY answer and nothing more: a direct-access
        block device, an optical drive, a device of another peripheral type, or
        nothing there (the no-device peripheral qualifier, or even INQUIRY refused
        with ILLEGAL REQUEST). A Bulk-Only device that STALLs GET MAX LUN has unit
        zero only, and one reporting sixteen or more units is outside the transport's
        four-bit unit field and refused rather than truncated. The scan is
        transport-generic: Bulk-Only units are scanned through
        `USBMassStorageUnits(pipes:interface:)` directly, an in-process xHCI boot
        composition scans its target with `USBMassStorageUnits(xhciUAS:)`, and UAS
        disks are made with `USBDisk(uas:logicalUnit:)`; every logical-unit channel
        shares its transport and carries the unit in every information unit. Each
        direct-access and optical unit (`diskLUNs`) is then brought up as a `USBDisk`
        of its own; whether it has a medium and what its geometry is remains the
        disk's own bring-up.
        The SCSI command contract stays serialized across all of an interface's
        units: the one worker the interface's composition is built around owns
        every disk it makes, so two units never have a command on the wire at
        once.

        `USBDisk` probes a LUN and its geometry. It supports read/write (10 and 16),
        SYNCHRONIZE CACHE, and FUA only if reported. It never retries an ambiguous
        write or exposes partial read data. Flushing a read-only unit is a no-op:
        nothing the driver wrote can be in its cache. Media changes invalidate the
        cached
        geometry. Bulk-Only reset recovery clears both endpoint halts and resets data
        toggles; a failed recovery detaches the transport. An optical unit is a
        read-only disk of its medium's geometry (a pressed CD or DVD in the drive,
        a boot stick's CD-ROM emulation unit) whatever the mode header's
        write-protect bit says: recordable optical media are written in the MMC
        write model, not with direct-access writes, and neither UNMAP nor the
        write commands reach such a unit.

        Writable SPC-3 or newer devices can advertise SCSI UNMAP. The driver checks
        the supported VPD page list, the LBPU flag and positive descriptor and LBA
        limits before advertising discard. One request emits one bounded descriptor
        without rounding or replay; it does not promise that reads return zero.

        `USBMassStorageNodeDriver` is the DeviceKit driver of a mass-storage
        interface's node (class 8, subclass 6, Bulk-Only protocol 0x50 or UAS
        protocol 0x62). It connects the node's `UsbDevice` endpoint, opens the
        ring session over memory the driver runtime grants, scans the interface's
        logical units — every unit of a Bulk-Only interface, and every unit a UAS
        target reports through REPORT LUNS, addressed over logical-unit channels
        sharing the one open session — and registers each served unit
        with the kernel block layer through `USBMassStorageEnvironment`, the seam
        the driver runtime implements: session memory, the session pump (the
        clock, and the wait that tells the USB host the ring has news and parks
        the worker on the session's signal), the per-unit block-device
        registration with its ring pair, epoch and pinned-page access, the
        completion-ring signal to the kernel, and the final release. The driver
        itself is portable: `blockRingSignalled()` is what the process's port
        loop calls when the kernel posts requests, and the worker inside it
        executes one request at a time across all of the interface's units,
        because the SCSI contract is serialized. Suspend is refused while a
        command is in flight and otherwise only closes the tap: nothing of the
        driver is on the bus between commands, and the USB host suspends the link
        itself when the controller sleeps. Stop and removal close the session,
        which ends a command in flight with its transfers cancelled — never
        replayed, as everywhere in this package — and wait the worker out before
        the rings' memory can be reused.

        `USBBlockService` accepts the existing A.4 block records on queue zero. Up to
        32 pinned vectors and 1 MiB of data are allowed per request. Every vector is
        validated before USB I/O; CPU mappings remain pinned for the serialized
        call, and only private bounce data reaches the controller. Malformed or
        old-epoch records have no completion. Zero operations use WRITE SAME only
        when the unit positively reports it, send one zero pattern block however long
        the range is, and honor the reported block ceiling. Zones and atomic writes
        remain unsupported and do not touch the disk. The block
        scheduler owns ring publication, pin retirement and client port completion.

        `PolledUSBStorage` is the dependency-free panic/dump-writer target. It is
        not a second runtime storage stack: constructing `PolledUSBMassStorage`
        takes over the xHCI controller after the running system is dead, resets it,
        claims firmware ownership, enumerates only a directly attached Bulk-Only
        mass-storage device on a root port, chooses its first alternate-zero BOT
        interface, and writes whole blocks with WRITE(10) or WRITE(16) followed by
        SYNCHRONIZE CACHE when the dump writer flushes. Hubs, multi-device topology
        and UAS are deliberately outside this writer: they multiply the number of
        state machines that would have to be taken down safely at panic time without
        making the boot disk's write itself more reliable. A unit that is absent,
        not direct-access, or write-protected is skipped; a write whose SCSI or USB
        outcome is unknown makes the writer fail closed rather than replaying it.

        The writer allocates nothing and owns no memory outside the caller's fixed,
        page-aligned work area. Pages are assigned in order to the DCBAA,
        scratchpad array, command ring, event-segment table, event ring, device
        context, input context, endpoint-zero ring, bulk-out ring, bulk-in ring,
        control descriptor buffer, CBW/CSW page and scratchpads; the remaining pages
        (up to 64 KiB) are the write buffer exposed as `transfer`. Register access,
        delay and bus-memory translation are composition protocols, so the same
        bounded logic runs against direct memory in a debug kernel and against the
        register-level simulated xHCI in tests. USB 2 and SuperSpeed root ports are
        both in scope; a SuperSpeed link that did not train is brought back with a
        warm reset and its warm-reset-change completion, not conflated with a hot
        reset's reset-change completion. All controller, transfer and device waits
        are bounded by `PolledUSBStorageLimits`.

        Run from this directory on macOS with QEMU installed:

        ```sh
        TARWIN_QEMU_X64="$(command -v qemu-system-x86_64)" swift test
        swift run -c release --package-path ../virtio/Tools/BlockQTest BlockQTest "$(command -v qemu-system-x86_64)" --usb-vtd
        ```

        The package test checks CBW/CSW framing, stalls, media changes and bad grants,
        runs Bulk-Only and UAS disks through the real xHCI core on the register-level
        simulated controller, including SuperSpeed UAS streams and high-speed
        stream-less operation, scans a five-unit Bulk-Only device (two direct-access
        units with media of their own, an empty unit, a unit of another device type
        and one that refuses even INQUIRY), brings an optical unit up as a
        read-only 2048-byte-block disk whose pressed bytes read back at its own
        geometry while writes never reach the bus, scans sparse multi-unit UAS targets
        and keeps their media separate over shared boot and ring-session logical-unit
        channels, and drives the same disk through the ring session
        transport: probe, reads and writes, a removal that detaches the transport
        and a host that stops answering. The polled panic writer is exercised on
        high-speed and SuperSpeed root ports, including warm-reset recovery of an
        untrained SuperSpeed link, partition bounds, non-disk units, absence of a
        device, and enough single-block writes to wrap its transfer and event rings.
        UAS is driven through the ring host at
        SuperSpeed with streams and at high speed without them, including automatic
        sense, protocol-error recovery and removal, then the package uses a QEMU UHCI controller and USB disk for scatter
        I/O through the block rings and completion port. The separate q35 check uses translated
        private pages, verifies with qemu-img that only the requested 4 KiB cluster
        was deallocated in a fully allocated qcow2 image, compares the complete
        virtual disk and drains the mappings.
        Neither is a native DeviceKit launch, physical USB test or power-loss
        durability result.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
