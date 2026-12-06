import DocKit

/// Snapshot, stopped-state and migration ownership in TVMM: what is machine
/// state, what stays host configuration, and why capture is atomic.
@DocPage(title: "TVMM snapshots and migration state", path: "tarwin/tvmm/snapshots")
enum TVMMSnapshots {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A TVMM snapshot is complete machine evidence at one stopped instant. It is not a copy of whichever files happened to be easy to reach. Capture stops and settles every vCPU, drains DMA and machine-lane work, records guest RAM with zero pages as holes, writes canonical stopped-state frames for every required CPU and device, captures writable disks and persistent memory at the same instant, synchronizes those files and publishes the manifest with one atomic rename. Before that rename there is no snapshot; after it the snapshot is independent of later machine execution.
        """#)

        DocText("Memory and incremental capture").docHeading(1).tocID("memory")

        DocText(#"""
        The memory image uses file offset as guest RAM offset. A full capture writes all nonzero pages. An incremental capture begins as a volume clone of its parent's image and rewrites only pages dirtied since that parent. Dirty evidence is the union of the hypervisor's guest-write log and TVMM's own device-write tracking because both write guest memory. Once copied, the clone shares unchanged extents without making deletion of any snapshot depend on another one. Cost is proportional to dirty data and fixed across chain length; a restore never walks ancestor snapshots.
        """#)

        DocText(#"""
        virtio-pmem is memory rather than a disk even though a host file backs it. Every machine with the fixed pmem device carries a separate memory file in the snapshot. Capture uses a host clone where available and otherwise copies data extents with holes preserved; restore installs the file before device state can make the flush queue live again. Because the hypervisor dirty log covers RAM rather than this direct file aperture, pmem capture is deliberately full rather than falsely incremental.
        """#)

        DocText("Stopped-state records").docHeading(1).tocID("stopped-state")

        DocText(#"""
        A stopped-state record is untrusted input on restore. CPU records are produced from validated hypervisor register-set reads and installed only into a machine of the same shape before it runs. PCI function records carry transport state, MSI-X state and the device model's queue positions followed by device-specific state. The record must decode exactly and completely: trailing bytes, impossible queue shapes, mismatched bus-master ownership or device-specific refusal leave the target untouched or reset, never half migrated. virtio-net's configurable RSS state is such device state only while RSS is the driver's currently selected steering mode. Its extension carries the exact key, hash types, unclassified queue, indirection table and transmit ceiling; an older automatic-steering record has no extension and remains valid rather than being reinterpreted as a new format.
        """#)

        DocText(#"""
        Not every host relationship is machine state. A live virtio-fs session belongs jointly to the device and the host folder service, so a folder device has a stopped-state record only while no session is live. Attempting capture while a session is live refuses the snapshot and changes nothing; a machine snapshotted before mount restores as the same waiting machine and can mount afterwards. Similarly, host entropy, open network sockets and input-router connections are configuration or live external attachments, not bytes a guest-owned record may recreate silently. The media services follow the same exactness rule: virtio-sound records only initially idle streams, and virtio-gpu records only a machine in which no host image or committed scanout/cursor state exists. Neither copies the service's host objects into a payload and calls that migration.
        """#)

        DocText("Disks and external files").docHeading(1).tocID("disks")

        DocText(#"""
        Writable disks are captured with the machine because their contents are part of observable machine state. Capture clones where the host file system can clone and otherwise copies data extents while leaving holes sparse. Restore replaces the image with the snapshot's exact-size capture before CPU or device state becomes live. Read-only disks are not captured because the machine cannot write them; changing them externally is a configuration change rather than snapshot corruption.
        """#)

        DocText(#"""
        Shared host folders are not copied into snapshots. They are external host files granted to the guest, and copying their whole trees would neither be bounded nor preserve the semantic of a live grant. Snapshot support therefore covers the device session state boundary, not folder content duplication. Operators needing content continuity must snapshot or version the backing folder through the host system that owns it.
        """#)

        DocText("Migration relationship").docHeading(1).tocID("migration")

        DocText(#"""
        Live migration uses the same canonical memory and stopped-state payloads as snapshots but frames them in revisioned, authenticated envelopes. Memory migration proceeds through initial precopy, iterative dirty passes and final stop-and-copy. The source tracks an exact accepted-page frontier so backpressure or reconnection retransmits the unaccepted suffix rather than restarting history or skipping pages. The stopped-state stream is separately framed but may share one confidential byte stream through explicit demultiplexing; authentication binds stream, direction, epoch, sequence and complete canonical frame bytes. Writable disks and virtio-pmem now have the same exactness rule in migration: an explicit `TVMT` storage stream names each object by kind, index and byte count, uses host sparse extents only as transfer evidence, requires contiguous complete coverage and finishes every object before the stream finish. Its frontier is one sequence, object ordinal and byte offset rather than a scan of transfer history.
        """#)

        DocText(#"""
        A snapshot capture drives the checkpoint state machine from stopped to captured only after all memory, CPU, device, disk and pmem inputs have committed. Cancellation is observed at bounded boundaries before the atomic manifest rename; after the rename cancellation is too late because the snapshot exists. Restore validates manifest and state stream before touching machine memory or devices. These ordering rules are the migration rules in slower form: no partial machine state is allowed to become observable merely because transfer framing succeeded.
        """#)

        DocText("Open boundaries").docHeading(1).tocID("open-boundaries")

        DocText(#"""
        The remaining migration work is not hidden by the snapshot implementation: host backing read/extent/write composition for the storage stream, every backend CPU/device payload installation, TRFS placement on a booted Tarwin and job charging are separate requirements. Migration key provisioning and confidential network transport now exist locally, but a snapshot passing on KVM still does not prove production host composition. Device payload coverage must be extended device by device with behavioral restore tests, never by serializing convenient host objects and calling the result complete.
        """#)
    }
}
