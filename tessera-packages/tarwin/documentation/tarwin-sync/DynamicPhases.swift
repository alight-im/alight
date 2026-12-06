import DocKit

/// Conceptual contract for Tarwin's dynamically registered phase barrier:
/// when machine parties may enter and leave a repeating rendezvous, how exact
/// registration capabilities preserve generation accounting and why sleeping
/// policy remains outside the primitive.
@DocPage(title: "Tarwin dynamic phase barriers", path: "tarwin/sync/dynamic-phases")
enum DynamicPhases {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Kernel composition often needs a repeating rendezvous whose membership is bounded but not constant. Processor hot-plug, device-tree preparation, update quiescence and multiprocessor maintenance all have phases in which every currently registered machine party must contribute exactly once before the machine may advance. `KernelBarrier` cannot express that shape directly because its party count is fixed for the lifetime of its storage. Rebuilding a barrier for every membership change would move synchronization lifetime into allocation policy and reopen the race between a membership edge and a completion edge. `KernelPhaser` closes that gap with fixed registration records, exact serials and one embedded FIFO wait queue beneath a single generation gate.
        """#)

        DocText("Registration is a synchronization capability").docHeading(1).tocID("registration-capability")

        DocText(#"""
        A phaser registration is not merely a thread identifier. It is a fixed capability held by the machine party that participates in successive generations: a CPU owner, device subtree, task group, memory owner or similarly bounded object. The capability carries a fixed slot and a serial. Deregistration invalidates every copy immediately, and reuse of the slot gives the replacement registration a new serial. A stale copy cannot arrive, retire another party or otherwise change phase accounting after its registration has ended.
        """#)

        DocText(#"""
        Registration joins the generation that is collecting arrivals at that edge. It does not complete the generation, because the new participant has not yet contributed. Each live registration may arrive at most once per generation. Duplicate arrival is refused as `.alreadyArrived` rather than counted again, so copied tokens cannot inflate the numerator. After the generation completes, the same live registration can arrive in its successor without re-registration.
        """#)

        DocText("Membership changes can complete a phase").docHeading(1).tocID("membership-completion")

        DocText(#"""
        Deregistration is part of generation arithmetic, not an independent table mutation. Retiring a party that has not arrived reduces the number of arrivals still required. If the remaining denominator has already been reached, the generation completes in that same serialized edge and every queued participant is released in FIFO order. This is necessary correctness rather than an optimization: otherwise one retired missing participant could strand every committed waiter forever even though no correct future action could satisfy the old count.
        """#)

        DocText(#"""
        A party that has already arrived may also deregister. Its committed arrival remains counted; this is the exact arrive-and-leave edge. If that membership change makes the numerator reach the reduced denominator, completion happens immediately. Retiring the final unarrived registration completes the empty generation. Vacuous completion is explicit evidence that no live participant remains accountable for the old phase, allowing later registrations to begin a clean successor rather than inheriting meaningless arithmetic.
        """#)

        DocText("Fixed storage shapes the proof").docHeading(1).tocID("fixed-storage-proof")

        DocText(#"""
        The maximum registration population is the caller-pinned registration table. The embedded wait queue must hold one fewer waiter than that maximum population: in the largest possible generation every registration except the completing one can be queued, while the completing arrival itself never queues. That initialization-time proof means valid admission cannot run out of waiter storage dynamically. The `.full` arrival result is retained only as fail-closed corruption evidence.
        """#)

        DocText(#"""
        Non-final arrivals occupy intrusive FIFO slots. Completion resets the count, advances the generation and publishes every release in the same outer gate. Fast participants can therefore enter the successor generation before every released thread has been scheduled again. Exact wait-ticket serials prevent a late timeout or cancellation addressed to the completed generation from consuming a successor use of the same fixed slot.
        """#)

        DocText("Timeout races have one winner").docHeading(1).tocID("timeout-races")

        DocText(#"""
        Cancellation retracts an arrival only while its exact ticket is still queued. Winning cancellation decrements the generation numerator, so that participant no longer contributes. When the same registration remains live its duplicate-arrival mark is retracted as well, allowing an explicit retry of the generation. The registration serial in the ticket keeps a predecessor's cancellation from clearing the mark of a replacement registration in the same fixed slot. If cancellation fails for a ticket the scheduler knows was live, generation completion has already won and the blocking adapter reports `.released`; it never erases a release merely because the scheduler resume edge was a timeout. The same linearization is used by the reusable barrier, latch, event, semaphore and sleeping-lock adapters.
        """#)

        DocText(#"""
        The phaser itself does not park a thread. `arrive` returns either completion evidence or an exact ticket. `arriveBlocking` composes that ticket with a `WaitQueueBlockingMachine`: the primitive owns admission and cancellation, while the scheduler machine owns blocking and readiness. Interrupt-safe forms mask only the generation-gate edges; the park remains a thread-context scheduler operation. This split keeps the primitive usable where machine evidence is serialized but scheduler authority is not available.
        """#)

        DocText("No owner means no invented inheritance").docHeading(1).tocID("no-owner-inheritance")

        DocText(#"""
        A phaser has no owner in the sense a mutex or address wait has one. The missing participants are a dynamic set, and the participant that finally completes a generation does not own the threads it releases. Priority inheritance to one thread would misrepresent the dependency. If a composition needs policy for an important missing participant, that policy belongs in the scheduler or in the subsystem that knows which registration is missing; the synchronization primitive preserves exact edges rather than fabricating donation.
        """#)

        DocText("Validation and scale evidence").docHeading(1).tocID("validation-scale")

        DocText(#"""
        The host tests exercise behavioral edges rather than representation constants: undersized waiter storage is refused, fixed registration capacity is exact, stale serials cannot act after slot reuse, duplicate arrivals do not change accounting, completion releases the exact FIFO batch, cancellation retracts only winning tickets, deregistration can complete a generation, arrive-and-deregister preserves committed work, vacuous completion is explicit, interrupt masks cover exactly the serialized edges and blocking adapters resolve timeout/completion races in the correct direction. A deterministic hostile stream of registration, arrival, deregistration and cancellation operations is checked against an independent registration-instance model. Scale evidence includes concurrent exactly-once completion at 128 parties, fixed-storage turnover across many generations and a generation-turnover benchmark for the hot non-sleeping path.
        """#)

        DocText(#"""
        `KernelPhaser` does not replace `KernelBarrier`. Use the fixed barrier when the party set is architecturally constant; its smaller contract is easier to inspect. Use the phaser when bounded membership itself is synchronization state. In both cases the primitive is evidence and admission only: thread blocking, readiness, timeout delivery and machine-specific scheduling policy remain explicit composition surfaces rather than hidden side effects.
        """#)
    }
}
