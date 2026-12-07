import DocKit

/// Conceptual guide to channels, namespaces and files in LibTesseraNative.
///
/// These subsystems share one rule: variable data crosses boundaries only
/// as exact wire evidence, while authority crosses as handles. This page
/// explains how channel wire format, startup messages, namespace records and
/// file I/O preserve that rule without allocation.
@DocPage(title: "Channels, files and namespaces", path: "tarwin/libtessera/channels-files-namespaces")
enum LibTesseraChannelsFilesNamespacesGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Channels, services, namespaces and files are all capability protocols, but they do not share one convenient abstraction. A channel message carries bytes and handles exactly once; a namespace operation returns a strict positional record; a file operation is either byte-granular positional I/O or memory-backed I/O whose authority comes from the file handle. LibTessera keeps those distinctions visible because collapsing them would either allocate hidden storage or turn one object's error and lifetime rules into another's.
        """#)

        DocText("Channel evidence").docHeading(1).tocID("channel-evidence")

        DocText(#"""
        Channel wire format v1 is canonical: little-endian fields, exact ordinal and transaction words, zero padding, bounded counts, well-formed UTF-8 for fields typed as String and no trailing bytes. A decoder that accepts a second spelling creates two protocols where the kernel implements one. LibTessera therefore validates the whole message before exposing a borrowing view, and validation failure produces no partially trusted record.
        """#)

        DocText(#"""
        A blocking `channelCall` is a kernel wait, not a client retry loop. Timeout leaves an undelivered or oversized reply owned by the channel so a later read can consume it; local shape failures happen before the kernel entry and consume nothing. Tests distinguish these outcomes by counting entries and by exercising the production decoder rather than scripting convenient errors.
        """#)

        DocText(#"""
        Handles in a message are transferred authority, not identifiers copied as integers. The system channel's attach, connect, service-list, lifecycle and event messages follow the same strict wire rules as ordinary messages. Event producers must use the exact canonical event constructors so a service cannot accidentally emit a plausible but malformed record.
        """#)

        DocText("Startup and launch records").docHeading(1).tocID("startup-launch")

        DocText(#"""
        Runtime startup is a composition over ordinary primitives. The bootstrap channel message is read into caller storage and decoded as the exact startup record. Duplicate startup tags, zero handles and invalid Presence placement are refused rather than normalized. Launch and entitlement memory are discovered through generic Object.info records, copied into caller-pinned memory and then exposed as strict borrowing views.
        """#)

        DocText(#"""
        Entitlements are not strings or arrays in the native profile. The page is a sorted vector, validated once for strict ordering and UTF-8 names, with binary search over caller-supplied offsets. A malformed page cannot lend authority by duplicate shadowing, and an absent entitlement is different from an entitlement with an absent value.
        """#)

        DocText("Namespace records").docHeading(1).tocID("namespace-records")

        DocText(#"""
        Namespace operations are asynchronous because lookup, creation, rename, watches and attribute changes can reach a file-system server or a slow backing store. Their submissions use the port/key completion contract. Output records are positional and exact: names are byte strings constrained by the namespace, display paths are validated UTF-8 only where the contract declares text, and vector counts must end exactly at the output boundary.
        """#)

        DocText(#"""
        The library does not infer file-system policy. Whether a node exists, whether a directory may be replaced, whether exchange is atomic, whether a watch can be installed and which attributes are writable remain kernel or server decisions. Client validation is limited to impossible local shapes such as empty or overlong names, embedded separators where they cannot be meaningful, malformed text in typed fields, undefined wire flag or rights bits and output buffers too small for fixed records. `NodeAttributes` follows the contract's separate selection and value spaces: mask bits choose modified, accessed, hidden and immutable individually, while the attribute word carries only hidden and immutable values and the reserved tail is encoded as zero in both call transports.
        """#)

        DocText("Node and file object information").docHeading(1).tocID("node-file-object-info")

        DocText(#"""
        Native Tarwin Nodes and Files are kernel objects, so their fixed version-1 records are available through the same `Object.info` capability boundary as tasks, streams and wake locks. `nodeObjectInfo` and `fileObjectInfo` are typed conveniences over that generic call: they select the topic equal to the object type, require version 1 and the complete fixed length, and decode the exact little-endian layout. They are not a second namespace operation and do not infer freshness by caching server identifiers in the client.
        """#)

        DocText(#"""
        The asynchronous `nodeInfo` operation remains the fresh-service query for a namespace operation chain, while the direct synchronous `fileInfo` remains the file data plane's call. The object-record conveniences are deliberately strict at the public boundary. Closed version-1 enumerations, undefined Node flag or attribute bits, rights outside the object model's bit space, undefined File mode bits and nonzero reserved bytes are kernel-contract corruption and produce no partially decoded value. Reserved bytes are not reinterpreted as extension payload inside version 1.
        """#)

        DocText("Files and memory-backed I/O").docHeading(1).tocID("files-memory-io")

        DocText(#"""
        File read and write use the contract's positional names `fileReadAt` and `fileWriteAt`. Scatter/gather vectors are caller memory and are marshalled as addresses and counts; completion arrives exactly once through the supplied port and key. A short output is a completion result, not something LibTessera reconstructs by issuing hidden trailing reads.
        """#)

        DocText(#"""
        `fileReadMemory` and `fileWriteMemory` are the large-transfer form. They exchange Memory object handles and offsets rather than copying through transient buffers. Locking, allocation, cloning, truncation and synchronization are file-object operations with distinct error semantics; they are not emulated by read/write loops because emulation would lose atomicity, hole behavior and exact failure evidence.
        """#)

        DocText("Required test shape").docHeading(1).tocID("test-shape")

        DocText(#"""
        Wire tests use independent encoders and hostile bytes: truncation at every boundary, nonzero padding, malformed UTF-8, impossible counts, duplicate startup tags, trailing bytes and wrong handle counts. Kernel parity tests submit the same public methods through the production argument decoders on all three instruction-set conventions. Scale work belongs in benchmarks over large service listings, deep namespace records, entitlement pages, positional I/O marshal paths and submission-ring batches, never in assertions about incidental limits.
        """#)
    }
}
