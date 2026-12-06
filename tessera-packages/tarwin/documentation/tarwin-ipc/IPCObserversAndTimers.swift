import DocKit

/// Conceptual documentation of the observers that complete on Tarwin's
/// ports: the signal observers of section 9.6, timer objects and their
/// per-CPU shards, system sleep behavior and the cancellation paths that
/// reach them.
///
/// Converted from the observer and timer sections of
/// `tessera-packages/tarwin/tarwin-ipc/README.md` with the timer decisions
/// of `docs/decisions.md`; the markdown originals remain canonical until the
/// DocKit pipeline renders this tree end-to-end.
@DocPage(title: "Tarwin IPC observers and timers", path: "tarwin/ipc/observers")
enum IPCObserversAndTimers {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Two families of asynchronous operation complete on ports: signal observers, which report changes in an object's signal word (section 9.6), and timer armings, which fire at deadlines on the clocks of section 17. Both are observers in one sense — they are armed against kernel objects, they complete exactly once per arming through the port the caller named, and they are cancelled by `Port.cancel`, by the close of the handle name they were armed through or by the destruction of what they watch.
        """#)

        DocText("Signal observers").docHeading(1).tocID("signals")

        DocText(#"""
        An object that has observers has one list of up to eight, taken from a fixed pool and found from the object's koid; while a list has an observer it holds a reference to its object. The kernel's machine tells the observer space what it is told: a signal change goes to the object's list, a port's rearm event to the rearm path, a cancellation to the cancelling path. Each only sets a flag, whatever lock it is called under. Settlement then delivers, in arming order, to the ports the observers name; a completion raises `READABLE` on the port and wakes one `Port.wait` sleeper, as a post does.
        """#)

        DocText(#"""
        The context settles before `Object.waitAsync` returns, and the kernel settles on its way out of every other call and from its timer tick while work is pending. Exhausting either the fixed observer storage or the destination port's completion reservations refuses the call with `OutOfMemory`; it is never `TooManyHandles`, which names handle-namespace capacity. A signal wait submitted through a port ring is the same operation, and its refusal completion carries the same error — one operation, one behavior, however it is entered. `ObserverSpaceBenchmarkTests` measures arming, firing and taking a one-shot observer, a signal change on an unobserved object and one report of a repeating observer with 16 and with 16,384 other objects observed.
        """#)

        DocText("Timer objects").docHeading(1).tocID("timers")

        DocText(#"""
        A timer object is on the clock its creation names. Timers fire at a deadline with a slack the caller states or the thread's QoS implies — up to 1 ms for `UserInteractive`, 5 ms for `Default`, 10% of the interval (at most 1 s) for `Background` — and the kernel coalesces timers within their slack to minimize wake-ups. Deadline timers are programmed on the per-CPU architectural timer; there is no periodic tick on idle CPUs or on CPUs running a single thread. The kernel drives the timer tables with Monotonic instants: it programs the CPU timer for the next deadline and fires what is due then.
        """#)

        DocText(#"""
        System sleep is explicit in the tables. On resume the kernel tells the tables how long the system slept before its next fire, which makes every Boot-clock timer whose deadline passed during the sleep due. Before a sleep the kernel sets the wake alarm to the next wake-source Boot deadline, or refuses the sleep while Monotonic wake sources are outstanding. Marking a timer as a wake source requires the `tessera.power.wake` entitlement, which the machine answers for the calling process.
        """#)

        DocText(#"""
        `Port.cancel` on the key of an armed timer withdraws the arming and completes it as Cancelled at once rather than at its deadline. A periodic timer whose port is gone stops at its next turn. Destruction of the timer object queues it, whatever lock the destroy arrives under, and settlement withdraws its arming — completing it as Cancelled — removes the object and retires its slot, with reclamation returning retired slots to the pool after the object space's read epoch. `TimerSpaceBenchmarkTests` measures a timer's whole life, a fire-and-wait cycle and a set-cancel-wait cycle with 16 and with 16,384 other timers armed in the same shard.
        """#)

        DocText("Observers through a ring").docHeading(1).tocID("ring")

        DocText(#"""
        The wait-signal and set-timer halves of a machine's ring backend reach the same spaces as the system calls. A ring turn holds the caller's handle table and the port, and an observer list or a timer shard is locked before a port everywhere else, so the turn takes them only without waiting. When a delivery or a fire holds the lock the backend answers busy: nothing is completed, the record stays in the submission ring, the port is owed another turn and a later turn carries the same record out.
        """#)

        DocText(#"""
        A timer that is armed on another port is busy as well: that arming is owed its Cancelled completion on a port the turn cannot lock, so the turn hands it to the superseded path, the next settlement withdraws and completes it, and the turn after that arms the timer. The ordering guarantee is exact — one timer has one live arming at a time — and it costs no scanning: the superseded arming is found through the same generation-checked token the cancellation path uses.
        """#)

        DocText("Validation").docHeading(1).tocID("validation")

        DocCode(#"""
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.ObserverSpaceTests'
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.TimerSpaceTests'
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.RingObjectTests'
        """#, language: "sh")

        DocText(#"""
        `RingObjectBenchmarkTests` measures a ring wait through to its completion, a ring timer through to its completion and the replacement of an arming on another port, with 16 and with 16,384 other objects observed and timers armed, and fails when the second costs more. The conformance guest's `ipc.port` and `ipc.ring` cases exercise the completion discipline on the emulator machines against the kernel packages directly.
        """#)
    }
}
