import DocKit

/// Landed Tarwin evidence supplement for 17900–17942.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2472-2532.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17900–17942", path: "tarwin/coverage/sequences-17900-17942")
enum CoverageSequence17900To17942 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17900–17942").docHeading(1).tocID("landed-evidence-supplement-sequences-17900-17942").docAttribute("tarwin.coverage.sequence", "17900-17942").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2472")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17900-17942").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2474-2476")

        DocMarkdown(#"""
        Boot, devices and conformance gates: W1 stage-1 verification now walks the protected firmware-measurement log exactly once, requiring the ordered PCR 8 archive and PCR 9 configuration extend events to carry exactly the reserialized digests, applying the developer-mode statement rule and comparing complete PCR 8/9 replays against live register reads before the pre-init PCR 10 replay is returned; `initSHA256` covers the entire signed init ELF rather than its archive directory entry, build ID or rounded code range. tarboot's SoC payload sizes its memory inventory exactly by counting the immutable device tree before reserving bank and reservation storage instead of shaping the payload to a fixed small machine limit. PCIe shared virtual addressing admission decodes real ATS, PRI and PASID capability evidence with ACS translation blocking, exact PASID-width and PRI-allocation selection and malformed-evidence refusal, implementing the remaining feature row of DV-062. Mirror-discovery validation materializes each HTTP/1.1 request as one immutable byte array rather than borrowing a string encoding that could mutate underneath the in-flight transfer. The platform gate now boots the x64 processor-admission probe beside the other embedded probes, the x64 user control-flow probe executes real CET state across the syscall-entry and IRET user-return objects in QEMU with incapable emulators reported as explicit non-evidence, and the tarwin-power nested packages normalized their test layout to lowercase `tests` directories with no behavior change.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17900-17942").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2478-2499")

        DocMarkdown(#"""
        Memory, hypervisor and virtualization: compressed-pool evacuation victims are indexed in caller-pinned victim-heap metadata keyed on exact free bytes, so the kernel memory-pressure composition answers victim selection from the heap root rather than scanning shard occupancy. Background LZ4-to-zstd recompression now joins the backing-transfer epoch composition: completing the transfer closes the old reverse-index ledger epoch for every later admission, and a still-live clone-shared source reopens honestly on its next fault. tvmm retains the exact guest input bytes of each waiting balloon command, so a memory-service retry never reinterprets bytes the still-uncompleted driver could have overwritten, with reset as the cancellation point that drops the retained snapshots. Nested stage-one translation is proven end to end through the machine's real EPT and sv48x4 stage-two radix tables with non-identity translations at both levels, hardware access-state updates pinned in machine memory at the translated table locations, and reflected permission faults naming the faulting virtual address while writing nothing.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17900-17942").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2500-2515")

        DocMarkdown(#"""
        Execution, security and diagnostics: x64 supervisor shadow-stack activation is a canonical proof composition with exact preactivation and postactivation control-word and SSP evidence and deliberately no returning install wrapper, because activation rewrites only its direct caller's return edge (SE-091). The hosted task gate and TLS veneers preserve x17 across the native bridge so a gate or TLS access cannot corrupt live user state (TA-018). Hosted exception-service release restores captured prior exception ports exactly once, then drains already-accepted requests through an independent control port rather than abandoning them. KMetal implements sparse resource binding under section 22.7 rules 4 and 5 with exact region, backing, context and epoch validation. The remote debug stub answers `qXfer:memory-map:read` with a canonical XML document derived from typed composition region facts, treating an overlapping, wrapping or unordered region list as no memory map at all (OB-125). These remain host, emulator, compile-gate and release-tooling development evidence, not release acceptance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17900-17942").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2516-2531")
    }
}
