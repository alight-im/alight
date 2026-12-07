import DocKit

/// Conceptual contract for Tarwin's translation shootdown coordinator: why
/// backing reuse is gated on per-CPU invalidation evidence, how generations
/// capture sparse exact target sets, and why abandonment exists as bounded
/// recovery rather than as completion.
@DocPage(title: "Tarwin translation shootdowns", path: "tarwin/sync/translation-shootdowns")
enum TranslationShootdowns {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Reusing backing memory while any CPU still holds a translation for it is memory corruption, so every invalidation a memory-management composition performs has to end in evidence: each target CPU performed its local invalidation and the architecture-required barriers after the request was published. `TranslationShootdown` is the coordinator for that evidence. It owns no translations itself; it owns the exact rendezvous between the memory-management initiator and the per-CPU mailboxes the architecture half serves. Broadcast invalidation instructions, local invalidation, inter-processor delivery and residency predicates are all caller-supplied architecture operations. The coordinator supplies what the architecture cannot: exact target capture, monotonic generation tickets, sparse completion polling and bounded recovery.
        """#)

        DocText("Generations never publish empty").docHeading(1).tocID("generations")

        DocText(#"""
        A shootdown generation begins with a ticket reservation separate from the active state. The initiator copies its explicit target list — or walks its residency predicate — into caller-pinned scratch while the reservation is held, publishes each target mailbox request and performs the architecture operations, and only then publishes the active ticket that admits pollers. This ordering closes the empty-completion race: a poller that ran before target capture could otherwise observe zero outstanding requests and report complete before any mailbox was even asked, making backing reusable while every required invalidation was still in the future.
        """#)

        DocText(#"""
        Tickets are odd and monotonically increasing. Oddness matters because abandonment and failed starts retire a ticket into the following even value, which is never servable: a stale acknowledgment or a retry's stale service can never be confused with live evidence for a current generation. Monotonicity means a newer request published to a mailbox is never moved backwards by an older generation's withdrawal.
        """#)

        DocText(#"""
        A failed start is not merely an inactive ticket. Target mailbox publication precedes broadcast, local invalidation and inter-processor delivery so a prompt target can serve delivery before the active word exists; consequently an architecture failure after publication must withdraw the exact ticket from every captured mailbox before releasing the reservation. Otherwise the caller would be told the generation never started while a later target CPU could still perform or acknowledge its stale work. Cancellation of the unpublished generation preserves any already completed local evidence as harmless history, removes all remaining servable requests, and only then admits the repair generation whose newer odd ticket is the sole valid evidence.
        """#)

        DocText("Sparse targets and the scale rule").docHeading(1).tocID("sparse-targets")

        DocText(#"""
        Completion polling scans only the captured target list, never the machine-wide CPU table. On a 4,096-CPU machine an ASID or PCID shootdown commonly targets a handful of CPUs, and an operation whose cost grows with the machine rather than with the work it performs violates Tarwin's scale rule. The explicit target-list start is the scale form for owners that already carry a CPU set; the predicate start remains for owners that do not. Duplicate entries in an explicit list are redundant targets rather than distinct evidence, because completion is a property of the target CPU, not of how many times it was named.
        """#)

        DocText(#"""
        The same rule shapes the scratch. Target capture copies into caller-pinned fixed storage once; nothing in the protocol allocates, and nothing re-walks the residency predicate after capture. Abandonment's withdrawal scan is likewise proportional to the captured target count, not to machine width.
        """#)

        DocText("Target service is a package boundary").docHeading(1).tocID("target-service")

        DocText(#"""
        `serveTarget` is the remote half of the rendezvous, spelled once in the package rather than reproduced in every interrupt handler. Service samples the exact owed mailbox ticket — never the coordinator's active word, because inter-processor delivery can legitimately run before that word admits pollers — performs the local architecture invalidation before acknowledging, and leaves an invalidation refusal unacknowledged. A synchronous broadcast invalidation publishes completion into every captured target mailbox, because its architectural contract already is evidence for those CPUs. Acknowledgment requires the newest exact ticket, and a post-acknowledgment request recheck makes a generation superseded during service explicit uncertainty rather than retry evidence.
        """#)

        DocText(#"""
        The ordering inside service is structural, not conventional. A handler that acknowledged before invalidating, treated an architecture refusal as completion or let an abandoned ticket satisfy its retry would each make backing look reusable while a CPU still held the translation. Because the package performs the sequence, those orderings cannot diverge between compositions.
        """#)

        DocText("Abandonment is recovery, not completion").docHeading(1).tocID("abandonment")

        DocText(#"""
        A published generation can fail to complete in bounded time for reasons no waiting can fix: a captured target CPU is removed, stops accepting inter-processor service or never finishes invalidation. Without abandonment every later shootdown would answer `.busy` forever, because starts are mutually exclusive. `abandon` first preserves completion when every captured target has already acknowledged — abandoning a finished generation is still completion — and otherwise, while the scratch gate and the generation reservation are both held, retires the active ticket, withdraws exactly that ticket from every captured mailbox and reports the pre-withdrawal unacknowledged count. Only then does the coordinator admit a repair generation.
        """#)

        DocText(#"""
        Abandonment never makes backing reusable; only a completed repair generation does that. What abandonment guarantees is that stale target work cannot satisfy the repair: withdrawn requests are replaced by the following even value, which is never a servable ticket, and acknowledgment performs a post-publication request recheck so a cancellation or retry racing target service is never reported as accepted completion evidence. Completion polling reads the active ticket and performs its terminal transition inside the same scratch-gate critical section, so a poll whose scan overlapped a withdrawal cannot mistake cancelled requests for acknowledgments.
        """#)

        DocText("Interrupt discipline").docHeading(1).tocID("interrupt-discipline")

        DocText(#"""
        Translation invalidation runs on memory-management, interrupt and machine-reset paths where the coordinator's scratch gate can be shared by an interrupted lower-priority context on the same CPU. The interrupt-safe forms mask only while that gate is owned: the explicit target copy, each predicate capture write, the captured-target completion scan and the abandonment evidence-withdrawal edge. Architecture broadcast and local invalidation, inter-processor delivery and residency predicates stay outside the mask, because the gate protects only scratch coherence — masking the complete architecture operation would add unbounded interrupt latency and lock-order inversion without protecting additional shootdown state. The exact caller token is restored after the gate is released.
        """#)

        DocText("The hosted binding").docHeading(1).tocID("hosted-binding")

        DocText(#"""
        `HostedTranslationShootdown` is the hosted machine's package boundary between the coordinator and the hosted translation hardware. It pins one CPU mailbox table and captured-target scratch for the machine, supplies broadcast invalidation where the unit has it, local invalidation on the initiating CPU and remote-call inter-processor delivery otherwise, and has each target serve only its own exact mailbox ticket before acknowledging. Range and whole-identifier invalidations run on their declared initiating CPU and validate their architectural input before reserving a generation, so malformed input can never consume or retire a live ticket. Offline or refusing remote delivery fails closed rather than being mistaken for evidence, and completion remains the coordinator's captured-target operation rather than a machine-width scan.
        """#)

        DocText("Validation evidence").docHeading(1).tocID("validation")

        DocText(#"""
        The host tests prove the behavioral contract: generations never admit pollers before target capture, failed broadcast and inter-processor starts withdraw every unpublished target request before retry, sparse completion scans only captured targets, target service acknowledges only after invalidation and refuses stale or abandoned tickets, acknowledgment before invalidation is impossible through the package boundary, abandonment preserves an already-complete generation, withdraws exactly the retired ticket and admits a repair whose completion is exact, and interrupt forms mask precisely their scratch-gate sections. The sparse-target benchmark executes the target service inside delivery at physical-CPU scale, proving polling cost follows the captured set rather than the machine. The hosted binding's tests cover non-broadcast remote invalidation before completion, broadcast synchronous completion evidence, malformed-input rejection before reservation, offline-target fail-closed recovery, mismatched-machine rejection and masked-target abandonment followed by exact repair completion.
        """#)

        DocText(#"""
        Compile evidence is part of the same contract. The coordinator lives in `TarwinSync` and is held to the freestanding Embedded Swift, strict-memory-safety and no-allocation kernel-profile gates of the package, because translation maintenance runs on the kernel's hottest memory-management paths in every image. Host evidence proves the portable protocol; the object code for the kernel targets is audited by the profile gates, and the composition obligations — supplying correct architecture operations, pinning mailboxes per CPU and driving repair after abandonment — remain with the memory-management owner.
        """#)
    }
}
