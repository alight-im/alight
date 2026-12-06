import DocKit

/// Trusted encryption and block-device composition for TRFS volumes.
@DocPage(title: "TRFS encryption and block devices", path: "tarwin/trfs/block-encryption")
enum TrfsBlockEncryptionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        TRFS treats storage encryption and block transport as part of the trusted volume boundary, not as driver policy. A driver never chooses the digest algorithm, sees volume keys or receives plaintext DMA of an encrypted volume. The filesystem chooses the sector transform, the security service supplies nonexportable key objects and the block layer supplies terminally retired DMA plus durable-write evidence.
        """#)

        DocText("Binding before key use").docHeading(1).tocID("binding-before-key-use")

        DocText(#"""
        `TrfsVolumeCryptoBinding` binds partition identity, key epoch, key-object identity and exact sector count. Construction of encrypted media requires the trusted block binding to match those facts before any cipher schedule is expanded. A key of another partition, geometry or epoch keys nothing; a retired or destroyed key keys nothing; failure leaves no initialized schedule behind.
        """#)

        DocText(#"""
        `TrfsVolumeKey` is the mount-composition edge. It derives the media binding from the security service's filesystem volume key and expands the tweak and data halves directly into pinned cipher storage while the kernel keyring lends them. Nothing returns raw key bytes. Portable and CPU-instruction cipher choices are made inside the same binding operation so identities cannot be mixed accidentally.
        """#)

        DocText("AES-256-XTS data units").docHeading(1).tocID("aes-xts")

        DocText(#"""
        The XTS data unit is one 4 KiB sector and its tweak input is the 128-bit little-endian partition-relative sector index. XTS supplies confidentiality for data at rest; it is not integrity and not crash recovery. Integrity comes from authenticated TRFS references and anchors, while crash recovery comes from append ordering, flush and alternating anchors.
        """#)

        DocText(#"""
        The portable AES implementation is fixed-storage and allocation-free. The CPU AES adapter implements the same boundary through AES-NI on x64, FEAT_AES on aarch64 and Zkne/Zknd on rv64. It initializes only when the instructions are present; composition then falls back to the portable cipher. Vector-register use is bracketed by the architecture's kernel vector discipline where the implementation uses vector state.
        """#)

        DocText("Ciphertext-only driver visibility").docHeading(1).tocID("ciphertext-only-driver")

        DocText(#"""
        Software-encrypted media owns private plaintext and ciphertext staging pins. Only the disjoint ciphertext span is granted to the driver. Read completion scrubs failed plaintext cache spans; write completion scrubs staging after terminal DMA retirement. A short or failed completion is never repaired into success. If revocation cannot complete, neither span is touched because the device may still translate it.
        """#)

        DocText(#"""
        Inline controller encryption is narrower, not broader, authority. The controller must prove hardware-wrapped keys and isolation that prevent the driver from reading or choosing key material. A trusted mount-time callback programs the wrapped key through an opaque binding. If that contract cannot be proved, inline encryption is not used and software XTS remains the correct path.
        """#)

        DocText("Block channel and restart").docHeading(1).tocID("block-channel-restart")

        DocText(#"""
        `TrfsBlockChannel` owns the kernel halves of the block ring pair and the scheduler. `begin` grants DMA spans and enqueues, `pump` validates posted completions and publishes further requests, and `end` retires spans. Several threads can hold outstanding commands while preserving scheduler order. A malformed, stale or unknown completion completes nothing and is reported as a fault.
        """#)

        DocText(#"""
        Driver restart is explicit epoch behaviour. Old grants are retired, unfinished commands replay in order on fresh rings and the interface resumes once. Removal completes all work as removed and refuses later work. This is why a completion cannot be retried into success: only the scheduler's epoch and replay protocol may reissue a command.
        """#)

        DocText("QoS and geometry").docHeading(1).tocID("qos-geometry")

        DocText(#"""
        Every block command carries the issuing thread's authenticated I/O class, lowered by the job ceiling. `TrfsBlockQosLink` composes a device-owner link with the block-QoS threading snapshot rather than duplicating ceiling arithmetic. A driver must not reinterpret the class as a hint it may raise. Where no thread exists, the composition states the class explicitly.
        """#)

        DocText(#"""
        Geometry is admitted before a partition view exists. The logical device block must divide the 4 KiB TRFS sector exactly. Zoned devices are refused for TRFS because the format rewrites alternating anchors in place and rewrites reserved extents rather than performing sequential zone writes. This refusal is format truth, not a missing optimization.
        """#)

        DocText("Flush, forced unit access and discard").docHeading(1).tocID("flush-fua-discard")

        DocText(#"""
        Publication flushes appended sectors before the anchor. On a device that states forced-unit-access writes, the anchor is one such write; otherwise it is a write followed by a flush barrier. A device with no flush command may report success only when its registration states that it has no volatile write cache.
        """#)

        DocText(#"""
        Discard is advisory and grants the driver no data access. Formatting may discard everything after the anchors before the first anchor; a writable mount may discard the swap extent once per boot. No sector named by a snapshot is ever discarded. Failure changes nothing because discard is a performance hint, not part of logical deletion.
        """#)
    }
}
