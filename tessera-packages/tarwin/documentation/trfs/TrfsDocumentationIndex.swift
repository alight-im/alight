import DocKit

/// Index of the TRFS storage documentation shard.
///
/// These pages explain the implemented storage filesystem as one system: the
/// immutable on-disk format, the publication and key boundary, the kernel
/// Node/File/Watch surface, the block-device path and the user-space server
/// protocol. They are conceptual documentation, while the exact normative
/// format remains `tessera-packages/tessera/roadmap/TRFS.md` and the evidence
/// ledger remains the Tarwin coverage and decision ledgers.
@DocPage(title: "TRFS storage", path: "tarwin/trfs")
enum TrfsDocumentationIndex {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        TRFS is Tarwin's native snapshot storage filesystem. It is not a POSIX filesystem, a reinterpretation of btrfs or a namespace layered on mutable directory records. Its correctness comes from a small set of rules that are visible in every layer: immutable backward-linked records, authenticated data and metadata references, copy-on-write indexes, append-then-flush-then-anchor publication and capabilities checked before any medium or server is touched.
        """#)

        DocText(#"""
        The documentation separates mechanism from composition. The TRFS package implements the format, namespace enforcement, pager binding, encryption transform, block-channel composition and server-volume client. It does not by itself choose a boot policy, provision keys, enumerate physical devices or start file-system server processes. Those are composition responsibilities, and tests are careful not to claim them.
        """#)

        DocText("Pages").docHeading(1).tocID("pages")

        DocText(#"""
        TRFS architecture (`tarwin/trfs/architecture`): the layer diagram in prose: media, journal publication, records and index, namespace capabilities, pager, keys and servers, with the ownership and failure boundary of each layer.
        """#)

        DocText(#"""
        On-disk format and recovery (`tarwin/trfs/format`): anchors, records, references, index trees, reserved extents, snapshots, clone behaviour and the damage cases a reader must reject rather than interpret as absence.
        """#)

        DocText(#"""
        Kernel objects and memory (`tarwin/trfs/kernel-objects`): how Node, File and Watch handles confine lookup and I/O, how byte-range locks and watches behave, and how file memory versions interact with File calls and writeback.
        """#)

        DocText(#"""
        Encryption and block devices (`tarwin/trfs/block-encryption`): trusted geometry and key binding, software and inline AES-256-XTS boundaries, ciphertext-only driver visibility, QoS stamping, restart and removal behaviour, forced-unit-access anchors, flush and advisory discard.
        """#)

        DocText(#"""
        Server volumes and removable media (`tarwin/trfs/server-volumes`): the Appendix A.5 ring protocol, confined one-name lookup, atomic append, watches, 9P and virtio-fs host/network volumes, writable FAT and exFAT behaviour, host-folder volumes and archive views.
        """#)

        DocText(#"""
        Validation and scale evidence (`tarwin/trfs/validation`): how to read host tests, independent reader/writer parity, embedded object checks, QEMU guest boots, power-cut matrices and scale benchmarks without treating one evidence class as another.
        """#)

        DocText("Reading discipline").docHeading(1).tocID("reading-discipline")

        DocText(#"""
        The roadmap document is normative when behaviour is described as a format requirement. The package README is the implementation map. These pages explain why the pieces fit together; they do not weaken failure rules. In particular an integrity or media failure is never absence, end-of-file, a zero page or permission to create a replacement object. A power-cut or protocol test proves only the model it exercises, while missing machine equipment is missing evidence rather than a pass.
        """#)
    }
}
