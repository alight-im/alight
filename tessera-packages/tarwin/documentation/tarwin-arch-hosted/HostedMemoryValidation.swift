import DocKit

/// Conceptual contract of hosted translation-cache validation and the
/// tarwin-mm host port: what the machine model promises, what the adapter
/// may infer, and why the evidence is development evidence rather than
/// reference-ISA acceptance.
@DocPage(title: "Hosted translation-cache validation", path: "tarwin/arch-hosted/memory-validation")
enum HostedMemoryValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The hosted architecture is useful for memory validation only because it models the part of translation behavior a kernel cannot correct after the fact: a processor may keep using a translation after the table entry it came from has changed. `HostedTranslationUnit` therefore keeps per-CPU translation entries until the architecture invalidates them. It deliberately does not speculate about when a real TLB would have evicted an entry. Missing invalidation is visible as continued access; correct invalidation is visible as the access faulting again.
        """#)

        DocText(#"""
        `TarwinArchHostedMM` is the host validation port for tarwin-mm. Its central type, `HostedUserInvalidator`, conforms `HostedTranslationUnit` to tarwin-mm's `TranslationInvalidator`. The port is intentionally small because the memory-management rules stay in tarwin-mm and the machine semantics stay in `TarwinArchHostedMachine`; the adapter's responsibility is only to choose an invalidation operation that covers the requested edit and returns after completion.
        """#)

        DocText("The invalidation contract").docHeading(1).tocID("invalidation-contract")

        DocText(#"""
        tarwin-mm asks for every cached translation of `[base, base + size)` in one address space to be removed from every processor that may hold one. A zero size is no work. A nonzero exact range must be complete before the invalidator returns, because the caller may immediately reuse the frames that the old translations named. Completion is architectural behavior, not a sleep, retry loop or best-effort hint.
        """#)

        DocText(#"""
        The hosted port first forms the exact machine operation. The base and size must be page-aligned, the size must be nonzero and representable as a page count, the end must not wrap and the entire byte range must lie inside the hosted user address representation. If those conditions hold, the unit's range invalidation is the smallest correct operation. The `tables` flag needs no extra hosted operation because the model caches translations as translations; it has no separate table-entry cache that can outlive the leaf invalidation.
        """#)

        DocText(#"""
        Anything the exact form cannot honestly cover widens once to the whole address-space identifier. This is the same direction as the hardware validation ports: remove more than requested, never less. An unaligned base, a size that is not a whole number of pages, arithmetic overflow and a range crossing the user-address boundary all take this fallback. In particular a range crossing the user boundary is not partially empty: the part below the boundary can still have cached translations, so silently accepting the machine's refusal of the exact form would be a correctness bug.
        """#)

        DocText("Broadcast and remote completion").docHeading(1).tocID("broadcast-remote-completion")

        DocText(#"""
        A hosted unit built with broadcast invalidation performs range and whole-identifier invalidations as machine operations. The unit waits until every online hosted CPU has ended its relevant in-flight accesses before returning. This is direct evidence of the section 18.3 completion rule.
        """#)

        DocText(#"""
        A broadcastless unit is not a lesser contract. Tarwin architectures without broadcast shootdown still complete invalidation through inter-processor interrupts. The hosted port therefore uses `HostedMachine.remoteCallAll(wait: true)` and runs the unit's local invalidation on every online CPU. Waiting is essential: returning after merely posting the interrupt would leave a window in which frames could be reused while another CPU still reached them.
        """#)

        DocText(#"""
        The machine's remote-call contract defines why offline, stopped and suspend-parked CPUs may be skipped: they execute nothing the invalidation can affect. The port does not add its own power-state policy. If a caller is not on a hosted CPU, there is no local half of the operation and no completion proof; the invalidator's `intact` bit becomes false. Once false it never becomes true again. That mirrors the hardware ports' terminal unknown-cache state: the kernel must not continue running an address space when it cannot know what translations remain.
        """#)

        DocText("What the tests prove").docHeading(1).tocID("what-tests-prove")

        DocText(#"""
        The port tests use the hosted machine's own translation cache as evidence rather than a parallel software model. They cache real host-backed pages on multiple CPUs, edit or withdraw the table entries and then ask the tarwin-mm port to invalidate. After an exact invalidation, the removed page must fault on every CPU while a neighboring page remains cached. After a malformed or boundary-crossing range, the whole-identifier fallback must remove even pages outside any possible exact interpretation. On a broadcastless machine, secondary CPUs remain online while CPU zero waits for the remote-call path; success means no CPU retains the withdrawn mapping when the port returns.
        """#)

        DocText(#"""
        A separate composition test instantiates tarwin-mm's production `DirectMapTableMemory` with the hosted invalidator. It allocates, clears, writes and releases real caller-owned table memory and observes the table memory's invalidation counter. This keeps the adapter honest in both directions: the machine model is not reimplemented in tarwin-mm, and the memory package's table lifecycle is not bypassed by tests that call the machine directly.
        """#)

        DocText(#"""
        The executable conformance registry carries the supplemental `hosted.memory.translation-invalidation` row. It caches two real host-backed user pages on two fresh hosted CPUs, removes one through the production invalidator shape, requires whole-machine completion in the machine's own stale-translation evidence, and proves by later CPU accesses that the removed page faults while its neighbour remains cached. This makes registry drift visible: if the memory validation port is not linked into the hosted composition, the row fails rather than leaving the port as package-test-only evidence.
        """#)

        DocText("NUMA topology evidence").docHeading(1).tocID("numa-topology-evidence")

        DocText(#"""
        The hosted machine also carries the section 32 node-population boundary in the place that can enforce it today: `HostedMemoryNodeTopology` admits at most 64 nodes, requires an exact square distance matrix with local diagonal entries, rejects duplicate CPU ownership and overlapping memory, and `HostedMachine.installMemoryNodes` publishes one topology only when every machine CPU is placed exactly once. The executable conformance registry carries `limits.numa-nodes` over that real machine behavior. It forms the 64-node boundary independently on two hosted processors, refuses 65-node, empty and malformed topologies before state exists, installs the boundary topology and then reads CPU placement, memory placement, distances and local/remote access accounting back from the machine.
        """#)

        DocText(#"""
        This row is deliberately narrower than the other memory-limit rows. tarwin-mm does not yet have a production NUMA placement or admission object for the hosted port to compose, so the case must not claim kernel memory-placement conformance. It is architecture evidence that firmware-visible node topology, exact section 32 cardinality and machine access accounting behave correctly beneath that future kernel composition. Once tarwin-mm gains the production placement surface, the same boundary must be driven through it rather than treating this machine-level row as the finished requirement.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        These tests are strong development evidence for the hosted model and for tarwin-mm composition. They are not native hardware or QEMU acceptance. They do not prove a reference-ISA TLB's replacement policy, table-walk cache behavior, broadcast ordering or permission-bit timing. Their role is narrower and still important: they make missing shootdowns, incorrect widening and incomplete inter-processor completion deterministic failures in host-side development, before the same production memory code is exercised on reference machines.
        """#)

        DocText("Production page-table composition").docHeading(1).tocID("production-page-table-composition")

        DocText(#"""
        `HostedTranslationFormat` is the hosted machine's user-table format. It deliberately keeps the geometry of the host-page profile — x64's 4 KiB or aarch64's 16 KiB four-level 47-bit shape — while giving the hosted machine an explicit validation encoding. The reference ISAs' bit-level encoders remain in `tarwin-mm/ports`; this port does not counterfeit one of those encoders. Its job is to make the production radix logic executable against hosted cache behavior.
        """#)

        DocText(#"""
        `HostedUserTableMemory` composes production `DirectMapTableMemory` with a reachability mirror. A child table written before its parent entry is linked is only shadow state; linking publishes the subtree in `HostedTranslationTable`, unlinking withdraws it, and teardown cannot leave translations behind merely because interior leaves were never zeroed. Grouped large-page hints are incomplete independent translations until the whole contiguous uniform group exists, when they become one hosted large translation. Hosted CPU access marks flow back through table-memory loads so the production aging scan sees a page used after the prior scan as hot. The mirror therefore preserves the ordering that matters to a walker, the cache granularity that section 13.2 requires and the access evidence section 13.6 ages.
        """#)

        DocText(#"""
        The behavioral tests publish, write-protect, remove, promote, split and destroy translations only through production `UserPageTable` operations. They then read and write through the hosted machine's own user-copy translation path. Cache hits, faults after invalidation, large-page counts, allocation-tag mismatches and final zero live-table state all come from the hosted machine or production table memory, never from a parallel oracle. A scale benchmark publishes eight times as many resident translations and checks that cost per page stays flat, because a correct edit pays for the entry and path it changes rather than scanning the address space.
        """#)

        DocText(#"""
        The remaining limitation is the host-memory model itself: leaf physical addresses must name memory inside the validation direct map, and cache-policy bits are carried through the format but do not change host cache behavior. Tagged large translations are represented as individually tagged pages because the hosted machine checks allocation tags by the page; the tests register that caller-owned memory and prove matching and mismatching pointer tags through the production table. Those are deliberate simulation boundaries. They do not weaken the ordering, reachability, invalidation, allocation-tag or untagged large-page evidence this port exists to provide.
        """#)
    }
}
