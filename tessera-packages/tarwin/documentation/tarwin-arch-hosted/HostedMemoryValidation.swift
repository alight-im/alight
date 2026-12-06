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

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        These tests are strong development evidence for the hosted model and for tarwin-mm composition. They are not native hardware or QEMU acceptance. They do not prove a reference-ISA TLB's replacement policy, table-walk cache behavior, broadcast ordering or permission-bit timing. Their role is narrower and still important: they make missing shootdowns, incorrect widening and incomplete inter-processor completion deterministic failures in host-side development, before the same production memory code is exercised on reference machines.
        """#)

        DocText(#"""
        The remaining architectural gap is a full hosted translation-table format port: mapping the production `UserPageTable` format onto hosted tables so table edits and cache evidence come from the same production object in one test. Until that exists, the hosted invalidator validates the shootdown boundary and composes with table memory, while `HostedTranslationUnit`'s own table model supplies the cache evidence.
        """#)
    }
}
