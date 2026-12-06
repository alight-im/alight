import DocKit

/// Conceptual documentation for compile-service sealed-code measurement,
/// streaming chain-table construction and object pager proof extraction.
@DocPage(title: "Tarwin sealed-code integrity", path: "tarwin/loader/sealed-code-integrity")
enum TarwinLoaderSealedCodeIntegrityGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Compile-service code does not become executable because an object was copied into memory. It becomes executable only after the object has been frozen, the exact frozen byte stream has been measured, the measurement has been sealed under compile-service authority and every later private frame has been proved against that sealed root. The immutable byte stream is the authority; the chain table is cached evidence that lets the pager check a frame without scanning the object.
        """#)

        DocText("Streaming measurement").docHeading(1).tocID("streaming-measurement")

        DocText(#"""
        A sealed object need not have one contiguous immutable file buffer. Its bytes may be distributed through memory-object pages that are readable only under memory-manager control. `SealedCodeIndex` therefore measures through a trusted chunk reader. The canonical chunk shape is unchanged: 1 KiB chunks except for a shorter final chunk, each compressed as a BLAKE3 chunk with its chunk index as the counter and no root flag in its chaining value. Interior nodes use the canonical left-complete tree shape, and only the root compression carries the root flag.
        """#)

        DocText(#"""
        The streaming fill uses one caller-owned scratch extent of at least 1 KiB. For every chunk it gives the reader a slice whose length is exactly that chunk's length, never a padded fixed-size block. The reader must fill every byte and answer success. It is trusted kernel composition code, not an untrusted object accessor: it may read the frozen object but must not write the chaining table, expand the scratch slice or perform externally visible work. A read failure produces no index, because there is no measured root that could safely be sealed.
        """#)

        DocText("Exact evidence storage").docHeading(1).tocID("evidence-storage")

        DocText(#"""
        The cache uses the same complete inorder layout as `Blake3ChainTable`. For `n` chunks it needs exactly `2n - 1` chaining-value slots. Chunk leaf `i` is at position `2i`, and each parent occupies the odd position determined by the canonical split of its subtree. An unpaired rightmost child is promoted unchanged without copying because its inorder position already names the same subtree at the next level.
        """#)

        DocText(#"""
        This representation removes the level padding and promotion copies of a tournament-array tree. The reduction is more than cosmetic: the pager can use one canonical proof generator for contiguous native-image tables and streaming sealed-code tables, so ragged trees cannot diverge in shape, ordering or flag handling. Backing capacity is exact rather than a lower bound. Before the first write construction proves that backing and chunk scratch are disjoint, so the cached evidence cannot overwrite the bytes being assembled.
        """#)

        DocText("Sealing and paging").docHeading(1).tocID("sealing-and-paging")

        DocText(#"""
        The index exposes a 256-bit measurement derived from its root-flag compression. A compile-service role may seal that measurement into a frozen `SealedCodeObject`; the seal is what authorizes later execution admission. Changing any object byte changes the measurement. A correct but differently generated tree is not itself authority and cannot substitute for a successful seal.
        """#)

        DocText(#"""
        At page-in the pager obtains only the sibling chaining values on the paths of the chunks in that page. The witness bytes are concatenated in the exact bottom-up order consumed by the canonical page verifier. The frame itself is hashed on every fault. A proof can make correct bytes cheap to admit, but it is verified against the root bound by the object's seal rather than against any mutable value supplied by the pager.
        """#)

        DocText(#"""
        If the frame is corrupt, substituted, placed at the wrong page or accompanied by a witness for another object shape, verification fails and the object is invalidated through its own `CodeSignatureInvalid` transition. The failure is terminal for that object. This fail-closed behavior is intentional: after unauthenticated bytes have reached a private executable frame, retaining part of the object would make later execution depend on evidence known to be inconsistent.
        """#)

        DocText("Required tests").docHeading(1).tocID("required-tests")

        DocText(#"""
        The behavioral tests compare streaming measurement with both the canonical whole-stream digest and the contiguous chain-table table byte-for-byte, including promoted children and ragged final chunks. They observe exact reader chunk lengths, prove every page of balanced and ragged objects through generated witnesses, and confirm that corrupt frames, wrong-page bytes, undersized witness storage, failed reads and overlapping backing or scratch are refused. The scale test compares witness extraction on a 256 KiB object with extraction on a 64 MiB object and requires depth growth rather than a scan of earlier chunks.
        """#)
    }
}
