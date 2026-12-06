import DocKit

/// Conceptual contract of Tarwin's compressed backing formats: why the reclaim
/// path uses standard LZ4 blocks, why background maintenance uses standard
/// zstd frames, and how tags, identity, validation and encrypted swap preserve
/// ownership while bytes move between representations.
@DocPage(title: "Tarwin compressed backing formats", path: "tarwin/memory/compressed-backing")
enum TarwinMemoryCompressedBackingGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Compression in Tarwin is a change of backing representation, never a change of logical memory. A compressed anonymous or copy-on-write page still belongs to the same object entry, still carries the same memory-tag obligation and still has exactly one ownership transition before a fault, read, pin or teardown may consume it. The compressed pool is therefore not a cache of bytes beside the memory object. It is backing storage whose identity, generation, codec and capacity are part of the memory owner's serialized state.
        """#)

        DocText("Two standard formats with different jobs").docHeading(1).tocID("formats")

        DocText(#"""
        The foreground reclaim path emits an LZ4 block. LZ4 is used there because reclamation latency directly determines whether memory pressure can be relieved before jetsam. The byte representation is the standard LZ4 block format, including its end-of-block rules: the final sequence is literal-only, a match starts at least twelve output bytes before the end and the final five output bytes are literals. The decoder validates those boundaries while it copies. Accepting a nonconforming stream would create a private dialect and would make damaged or foreign pool bytes meaningful in a way the specification never authorized.
        """#)

        DocText(#"""
        Background maintenance recompresses long-unused LZ4 blocks into zstd level-1 frames. zstd is used there because density matters more than the extra CPU time of entropy coding, and because the work is explicitly maintenance rather than the synchronous reclaim edge. The frame format remains standard zstd: host parity evidence on macOS and Linux decodes emitted frames with the reference library, while damaged input is either refused or decoded only inside the fixed logical size. The fault-side decoder is not limited to the encoder's own byte choices within that format: raw, run-length and Huffman literals are accepted, and sequence tables may be predefined, single-symbol, transmitted or repeated from an earlier block of the same frame. Accuracy logs above the kernel tables' fixed width, dictionaries and content checksums remain outside the published kernel subset and are refused rather than guessed. Recompression preserves the compressed-page identity even when its byte position or representation changes.
        """#)

        DocText("Identity outlives byte position").docHeading(1).tocID("identity")

        DocText(#"""
        A compressed block is named by segment, serial and slot generation evidence, not by its byte offset inside a shard. Victim-shard evacuation may move bytes to reduce fragmentation, but it preserves that identity and object entries continue to name the same compressed page. This separation is what lets evacuation be maintenance: no translation, object owner, reverse-index relation or fault in flight needs to be retargeted merely because storage moved inside the compressed pool.
        """#)

        DocText(#"""
        The reverse translation index nevertheless treats compressed storage as a distinct backing namespace. A resident frame number, a compressed slot and a swap slot may numerically coincide without being the same backing. Revocation and handoff therefore operate on typed identities. Before compressed bytes are discarded, swapped or restored, the director proves that no consumer still publishes access to the exact old identity; after restoration, publication validates that the memory owner now names the replacement resident frame for the same logical page.
        """#)

        DocText("Tags are data, not metadata hints").docHeading(1).tocID("tags")

        DocText(#"""
        On systems using memory tagging, allocation tags are part of the logical content that must survive compression and swap. The compressed representation therefore covers the page and its tag bytes as one logical unit. A restoration that reconstructs page bytes but loses tag state is not a successful backing completion; it is backing failure evidence. This rule prevents a compressed round trip from silently weakening the same memory-safety contract the resident page had before reclamation.
        """#)

        DocText("Validation, capacity and failure").docHeading(1).tocID("validation")

        DocText(#"""
        Compressed-pool storage is wired kernel memory, so it has no attacker-facing authentication rung of its own; slot, serial, generation and codec metadata are the ownership evidence. Format validation bounds how those bytes may be interpreted: interpreting them as LZ4 or zstd cannot walk outside the input, exceed the fixed logical output or accept a representation outside the named codec. Output-capacity failure publishes nothing. A partially written scratch frame is discarded rather than becoming backing evidence. Swap adds authentication only at the point bytes leave kernel memory for storage.
        """#)

        DocText(#"""
        Pool capacity is fixed provisioned storage. Selection uses exact age buckets, shard utilization indexes and bounded victim evidence rather than scanning compressed-block history. When no shard can hold a block, compression fails honestly and the page remains resident; the reclaim planner can then choose another rung. Failure never leaves both a compressed and uncompressed owner of the same logical bytes.
        """#)

        DocText("Encrypted swap is another representation change").docHeading(1).tocID("swap")

        DocText(#"""
        Swap is available only on laptops, desktops and servers. Where it is configured, the coldest compressed blocks are written to TRFS through the swap ledger with the per-boot key, per-slot nonce generation and authentication metadata. The key never leaves kernel ownership. A slot nonce distinguishes generations of the same physical swap position, so a stale fault or object entry cannot restore bytes written for an earlier occupant. Phones, tablets, consoles and home devices do not acquire a weaker substitution for this contract: the swap rung simply does not exist there.
        """#)

        DocText(#"""
        Swap-in is the inverse ownership transition. The fault director admits the exact backing generation, revocation drains consumers that still name the compressed identity, the memory owner reads and authenticates the swap bytes, decompresses into replacement resident storage and only then publication may occur. Completion evidence distinguishes reclamation pressure from corrupt or stale backing; the former can wait, while the latter can never become zero-filled or partially repaired memory.
        """#)

        DocText("Ordering with maintenance").docHeading(1).tocID("maintenance")

        DocText(#"""
        Aging, recompression and evacuation share one pressure-pass epoch and one bounded quantum. Recompression runs first because it shrinks storage in place. Evacuation receives only remaining operations and only after clean evidence that recompression did not fail or leave an unfinished transfer. This ordering keeps maintenance proportional to the quantum rather than to pool history and prevents byte movement from hiding an ownership invariant failure.
        """#)
    }
}
