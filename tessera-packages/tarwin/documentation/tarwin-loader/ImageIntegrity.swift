import DocKit

/// Conceptual documentation for Tarwin native-image integrity, the chained
/// measurement tree and the production pager's proof extraction.
@DocPage(title: "Tarwin image integrity and paging proofs", path: "tarwin/loader/integrity")
enum TarwinLoaderIntegrityGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A Tarwin native image is executable only after its immutable bytes have been authenticated as a whole. Authentication is never established piecemeal: the signed build identifier is the BLAKE3 root of the exact byte stream the signer measured, with the image identifier bytes logically zeroed while the identifier itself is being computed and with raw signature bytes excluded where the wire format defines that exclusion. The loader may cache interior chaining values, but those values are only rebuildable evidence. Authority remains the authenticated root.
        """#)

        DocText("Measurement boundary").docHeading(1).tocID("measurement-boundary")

        DocText(#"""
        The measured stream is divided into chunks of 1 KiB except for a shorter final chunk. Each chunk is compressed as a BLAKE3 chunk using its chunk index as the counter, the chunk-start and chunk-end flags at exactly the first and final 64-byte block, and no root flag in its chaining value. Interior nodes compress the left and right child chaining values with the parent flag. Only the final root compression carries the root flag. This distinction matters because a parent chaining value cannot later be converted into a root: the root flag is part of the compression input, not metadata attached afterwards.
        """#)

        DocText(#"""
        The tree shape is the canonical left-complete BLAKE3 shape. A subtree covering a power-of-two number of chunks splits evenly. Any other subtree splits after the greatest power of two strictly below its chunk count. An unpaired rightmost child is promoted unchanged; promotion is not a compression and consumes no proof word. Shape is derived from the authenticated byte count alone. A proof never carries width, direction, height or root bits that a verifier is expected to trust.
        """#)

        DocText("The pager chain table").docHeading(1).tocID("chain-table")

        DocText(#"""
        `Blake3ChainTable` is the production pager form of that tree. For `n` chunks it occupies exactly `2n - 1` caller-pinned chaining-value slots in inorder positions. Chunk leaf `i` is at position `2i`. An interior node occupies the odd position fixed by the left-complete split of its own chunk range. Because a position is intrinsic to the subtree, promoting an unpaired node requires no copy: the value is already where later parent construction expects it.
        """#)

        DocText(#"""
        Every value stored in the backing is a chaining value with the root flag clear, including the value at the tree-root position. The authenticated root is stored separately in the table value returned at construction. This separation prevents the pager from mistaking an unfinalized interior compression for a signed measurement while still allowing every interior node to be reused as ordinary BLAKE3 chaining input.
        """#)

        DocText(#"""
        `blake3FillChainTable` hashes the immutable image once at load or finalization. Before the first write it proves that the backing has exactly the geometric capacity and is disjoint from the immutable source bytes. Construction is iterative and allocation-free: it writes leaves, then pairs already materialized child subtree roots level by level. A malformed extent is refused before the first write rather than repaired after partial corruption.
        """#)

        DocText("Proof extraction").docHeading(1).tocID("proof-extraction")

        DocText(#"""
        Fault-in does not re-read or re-hash the rest of the image. `Blake3ChainTable.proof` derives the path shape from the table's byte count and copies sibling chaining values in bottom-up order for each requested chunk. For a range of chunks the output is the concatenation of the independent per-chunk sequences because that is the exact wire form consumed by `verifyFilePage`; shared ancestors are therefore repeated when consecutive chunks need them. Extraction is proportional to tree height and the number of requested chunks, not to image size or to the number of pages already faulted.
        """#)

        DocText(#"""
        Empty ranges, ranges outside the measured chunk count, out-of-image chunks, undersized output and output overlapping the immutable table all fail before the first witness byte is written. A caller never receives a partial proof that happens to verify a prefix. The immutable backing itself must remain pinned for as long as proofs may be extracted.
        """#)

        DocText("Page verification and failure").docHeading(1).tocID("page-verification")

        DocText(#"""
        The pinned frame being mapped is hashed on every page-in. `verifyFilePage` accepts only a supported whole page geometry, hashes the frame's file-backed bytes chunk by chunk, consumes exactly the sibling bytes required by the canonical shape and requires the tail after end-of-file to be zero. The proof verifies against the authenticated root supplied independently by the loader. A correct table can make verification fast, but it cannot authorize a root.
        """#)

        DocText(#"""
        On a proof mismatch the page is discarded and the owning code object is terminated as `CodeSignatureInvalid`; later pages are not published through the same invalidated object. This is deliberate fail-closed behavior. A transient storage or memory error is indistinguishable from substitution of code bytes, and continuing after either would let execution depend on unauthenticated text.
        """#)

        DocText("Sealed compile-service objects").docHeading(1).tocID("sealed-code")

        DocText(#"""
        Compile-service sealed code uses the same canonical measurement tree and the same inorder evidence table, but its input is not necessarily one contiguous file image. `SealedCodeIndex` measures a frozen memory object through a trusted chunk reader, using one caller-pinned scratch chunk and exact final-chunk lengths. Its backing has the exact `2n - 1` slot chain-table geometry rather than a level-padded tournament array. Once sealed, its root is authority in exactly the same way as a native image identifier: cached chaining values are rebuildable evidence and cannot authorize execution.
        """#)

        DocText(#"""
        At fault-in the object's pager extracts the canonical sibling sequence for the chunks of exactly one frame, hashes the frame and verifies it against the sealed root. A corrupt, substituted or wrongly positioned frame invalidates the object rather than leaving a partially trusted executable mapping. The detailed object-lifecycle and streaming-construction contract is in `tarwin/loader/sealed-code-integrity`.
        """#)

        DocText("Relationship to image identity and signatures").docHeading(1).tocID("identity-and-signatures")

        DocText(#"""
        Note type 1 of a finalized Tarwin image carries the 32-byte BLAKE3 image identifier. The hybrid signature note carries the Ed25519 and ML-DSA-65 signatures over the canonical transcript whose domain separator is the ASCII string `Tarwin native image v1`. The signature authenticates the image as a whole before any loader write or execution. Page-integrity witnesses then prove that each private frame admitted later is consistent with that already authenticated measurement. Neither mechanism replaces the other.
        """#)

        DocText(#"""
        The chain-table tests pin this separation behaviorally: roots are compared against the existing whole-image digest across balanced, promoted and ragged trees; every chunk proof is consumed by the canonical verifier; malformed requests leave output untouched; and extraction cost is measured on a 16 MiB image. These are integrity and asymptotic-cost tests, not benchmarks of cryptographic throughput.
        """#)
    }
}
