import DocKit

/// Conceptual documentation for x64 data-cache writeback, invalidation and
/// cache-line placement maintenance.
@DocPage(title: "x64 cache maintenance", path: "tarwin/arch-x64/cache-maintenance")
enum X64CacheMaintenanceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        x64 data caches are coherent for ordinary DMA, so most kernel memory never needs manual cache maintenance. The architecture nevertheless has exact cache-line operations whose meaning matters for persistent memory, strongly ordered storage boundaries and deliberate cache placement. Tarwin's x64 port exposes those operations only after CPUID evidence, canonical range validation and instruction selection have been proved. It does not turn them into a general cache-flush convenience.
        """#)

        DocText("Evidence before execution").docHeading(1).tocID("evidence-before-execution")

        DocText(#"""
        The baseline operation is CLFLUSH, and CPUID leaf 1 also supplies the cache-line width in eight-byte units. The port refuses the maintenance surface when that baseline evidence or a nonzero width is absent rather than assuming the familiar 64-byte line. CLFLUSHOPT and CLWB are independent CPUID leaf 7 EBX features, while CLDEMOTE is leaf 7 ECX evidence. Feature rows stay paired per CPU so width and instruction availability cannot be assembled from unrelated processors.
        """#)

        DocText(#"""
        Machine-wide evidence intersects instruction availability across CPUs. If reported line widths differ, the common pass uses the smaller interval. That can produce redundant operations on a wider-line CPU but never skips a line of the narrower machine. Using the wider interval in the opposite direction could skip lines entirely, so it is not an admissible shortcut.
        """#)

        DocText("Meanings are not interchangeable").docHeading(1).tocID("meanings")

        DocText(#"""
        A writeback request asks that dirty data reach the memory backing the line; the line may remain cached. CLWB is preferred when present because it preserves that possibility. CLFLUSHOPT or CLFLUSH is still a correct writeback answer, although both also invalidate the line. A writeback-and-invalidate request has a stronger meaning: CLWB is never a substitute because it does not guarantee invalidation. Demotion is different again and has no flush substitute because it expresses cache placement rather than durable writeback.
        """#)

        DocCode(#"""
        writeBack                 -> CLWB, else CLFLUSHOPT, else CLFLUSH
        writeBackAndInvalidate    -> CLFLUSHOPT, else CLFLUSH
        demote                    -> CLDEMOTE, otherwise unavailable
        """#, language: "text")

        DocText(#"""
        The selected instruction is explicit evidence. A caller can therefore tell whether invalidation was guaranteed and whether the operation was weakly ordered. Silent substitution would make host tests, machine probes and persistence reasoning describe different machines.
        """#)

        DocText("Range and ordering discipline").docHeading(1).tocID("range-and-ordering")

        DocText(#"""
        A maintenance range is a nonempty linear byte range wholly inside one canonical half for the paging width. It cannot wrap the address space, cross the non-canonical hole or cross the user/kernel boundary. Validation does not prove translation or permission; those remain the memory owner's responsibility. The validated range is decomposed into every architectural cache line it intersects.
        """#)

        DocText(#"""
        Cache instructions may name any byte inside a line. The first probe is therefore the range's first byte rather than an address rounded downward into memory the owner may not have proved mapped. Later probes advance by the reported width and the final probe is clamped to the range's last byte. Every probe remains inside the validated byte range while covering every intersected line.
        """#)

        DocText(#"""
        CLFLUSH is architecturally ordered, while CLFLUSHOPT, CLWB and CLDEMOTE are weakly ordered optimized forms. The execution composition issues SFENCE exactly once after the line pass when one of those weakly ordered forms was used. Durability or cache-placement completion may be published only after that boundary. Repeating a fence per line would be correct but needlessly expensive; omitting it would let later evidence overtake the maintenance operation.
        """#)

        DocText("Ownership boundaries").docHeading(1).tocID("ownership-boundaries")

        DocText(#"""
        The local machine hook executes exactly the selected instruction on the calling CPU. It carries no allocation, retry loop, translation lookup or remote-processor behavior. A pass over another CPU's view of memory is not needed for ordinary coherence, but persistence-domain policy, memory lifecycle and serialization with device or file-system operations belong to the composing owner. The architecture port supplies the machine primitive, not permission to use it.
        """#)

        DocText(#"""
        Host tests cover CPUID admission, instruction substitution rules, machine-wide intersection, canonical-half and wrap refusal, exact line probing for unaligned ranges, refusal before machine access, fence ordering and linear-time validation at scale. They are behavioral host evidence only. A booted x64 probe remains necessary before claiming target execution of the cache instructions themselves.
        """#)
    }
}
