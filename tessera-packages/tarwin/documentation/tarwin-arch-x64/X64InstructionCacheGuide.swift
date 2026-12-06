import DocKit

/// Conceptual documentation for x64 instruction-cache publication after
/// kernel or user instruction bytes are replaced.
@DocPage(title: "x64 instruction-cache publication", path: "tarwin/arch-x64/instruction-cache")
enum X64InstructionCacheGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        x64 does not have the separate manual instruction-cache maintenance operation that aarch64 and rv64 need. Instruction fetches are coherent with data stores and with other logical processors of the machine. Tarwin therefore performs no cache-line clean, invalidate or broadcast maintenance on x64. The architectural remainder is narrower: after replacing bytes that the executing CPU may already have fetched or decoded speculatively, that CPU must pass a serializing instruction boundary before control reaches the replacement.
        """#)

        DocText("Why serialization remains").docHeading(1).tocID("why-serialization-remains")

        DocText(#"""
        Coherence makes the new bytes visible; it does not rewind work the front end already performed. A CPU can hold an older decoded instruction, prefetch or branch prediction for an address whose backing store has just changed. CPUID is a serializing instruction on x64: it drains the earlier instruction stream before later instructions execute. The architecture port uses CPUID leaf zero and discards its feature data because the operation is needed for ordering, not discovery.
        """#)

        DocText(#"""
        This boundary is local to the CPU that will execute the replacement. It is not a remote cache operation and it does not replace the composing kernel's normal cross-processor synchronization. If one CPU patches code and another CPU will execute it, the composition must publish the memory and control-flow update with the correct synchronization. The executing CPU uses the serializing boundary when it may have fetched the old bytes.
        """#)

        DocText("Validated publication ranges").docHeading(1).tocID("validated-ranges")

        DocText(#"""
        A publication range is a byte range because x64 instructions are variable-length. It is valid only when it is nonempty, does not wrap the 64-bit address space and lies wholly inside one canonical half for the machine's paging width. A range cannot cross the non-canonical hole or the user/kernel boundary and still be one coherent publication. The low-half rule is Tarwin's user canonical rule, so the null-guard region below 2^32 is never instruction publication even though the architecture would call some of those addresses canonical.
        """#)

        DocText(#"""
        The validated value carries its first address, byte count, last byte, canonical half and paging width. Keeping the last byte as precomputed arithmetic evidence prevents each consumer from repeating an overflow-prone end calculation. Validation is deliberately independent of translation, permissions and lifecycle: those remain the memory composition's proofs. This surface answers only whether the bytes form one architecturally meaningful replacement range.
        """#)

        DocText("Single patches and batches").docHeading(1).tocID("batches")

        DocText(#"""
        One validated publication serializes the executing CPU once after the replacement stores. A patch that touches several disjoint ranges still needs only one serialization before execution, but all of its input ranges must validate before any output publication is staged. The batch constructor therefore validates the complete input first and writes no partial output when one element is malformed. That ordering prevents a half-formed patch from being serialized and entered merely because its first range happened to be valid.
        """#)

        DocCode(#"""
        validate every replacement range
        store every replacement byte through the owning memory path
        serialize instruction fetch on the executing CPU
        enter the replacement
        """#, language: "text")

        DocText(#"""
        The batch publisher performs exactly one serializing boundary for the validated set. Repeating the boundary per range would be correct but wasteful; omitting it because the cache is coherent would be incorrect wherever the old bytes may already be in the front end.
        """#)

        DocText("What this does not mean").docHeading(1).tocID("non-goals")

        DocText(#"""
        The primitive does not make writing executable memory safe. W^X policy, executable-producer admission, translation ownership and the exact memory-write path belong to the loader and memory compositions. It does not publish to another CPU by itself, does not invalidate branch predictors as a speculation control and does not replace the serializing operations required by privileged-register or paging changes. It is solely the instruction-fetch coherence boundary for replaced instruction bytes.
        """#)

        DocText(#"""
        Host tests prove canonical-half acceptance, hole and wrap refusal, no serialization on malformed input, whole-before-write batch validation, one serialization for a prepared batch and linear-time validation at scale. A booted probe that replaces and executes instructions is the corresponding machine evidence; until that equipment result exists, the host behavior must not be described as target acceptance.
        """#)
    }
}
