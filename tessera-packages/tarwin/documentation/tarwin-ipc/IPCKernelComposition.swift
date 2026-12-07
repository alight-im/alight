import DocKit

/// Conceptual documentation of the IPC kernel composition: the fixed object
/// pools of `TarwinIPCKernel`, deferred close and reclamation, settlement
/// discipline, per-CPU service state, ring execution contexts and the
/// cancellation index of closing handle names.
///
/// Converted from the kernel sections of
/// `tessera-packages/tarwin/tarwin-ipc/README.md`; the markdown original
/// remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "The Tarwin IPC kernel composition", path: "tarwin/ipc/kernel")
enum IPCKernelComposition {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `tarwin-ipc/kernel` (`TarwinIPCKernel`) is the owner of IPC objects in the native kernel: channels, ports, signal observers, services, timers and the asynchronous calls outstanding on channel ends. It is a package of its own because the kernel call context it joins depends on the portable core, and because the kernel profile gate holds it to stricter rules than the portable modules: strict memory safety with no unmarked unsafe construct, the kernel checker over the module's SIL for each target, no unwind tables and no floating-point or vector registers in the aarch64 object.
        """#)

        DocText("Fixed pools and exact lookup").docHeading(1).tocID("pools")

        DocText(#"""
        Every object space is a fixed pool in storage the composition pins at boot. An object is found from its header address by arithmetic and from its koid through a chained index, so no operation's cost grows with the number of objects. A slot is retired on destruction and returns to the pool only after the object space's read epoch, because a concurrent reader may still hold the address it found under the epoch. Exhaustion of the fixed pools is `OutOfMemory`, as it is for the object space's other boot-storage pools; it is never `TooManyHandles`, which names handle-namespace capacity.
        """#)

        DocText(#"""
        Closing is deferred everywhere. The close hooks only queue an end or object, and settlement — running outside the releasing path's locks — shuts queues, drops unread handles, tells peers and cancels what the object owed. The context settles pending closes before a call returns, so the peer of a closed end sees `PEER_CLOSED` at once, and the kernel calls settle and reclaim from its timer tick while work is outstanding. The discipline has one purpose: nothing is torn down under a lock its teardown would invert, and channels sent through channels are destroyed without recursion.
        """#)

        DocText("The cancellation index of a closing name").docHeading(1).tocID("name-close")

        DocText(#"""
        Closing, replacing or transferring a handle name cancels the asynchronous operations started through it (section 9.1): signal observers, timer armings and every other operation that reserved its completion with that name as its owner. An operation started through a duplicate, or through another process's name of the same number, is untouched. The kernel's machine passes the invalidation to the port space, which keeps an index from process and name to the completion slots reserved through that name — one entry per completion slot of the pool, so the index cannot run out. Every reservation made while a port's lock is held is entered before the lock is released, whichever backend made it.
        """#)

        DocText(#"""
        The invalidation runs under the closing process's handle-table lock and only queues the name's entries. Settlement then asks each entry's port to cancel what the name still has pending there and tells the machine, which routes the cancellation to the backend exactly as `Port.cancel` does; the backend's own settle posts the Cancelled completion. An entry whose operation ended stays until its slot is reserved again or its port is destroyed; it costs a later close of that name one look at a port that answers nothing pending. `NameCloseBenchmarkTests` measures duplicate, arm, close and take of the Cancelled completion with 16 and with 16,384 operations armed through other names, and fails when the larger costs more.
        """#)

        DocText("Per-CPU service state").docHeading(1).tocID("per-cpu")

        DocText(#"""
        The kernel service space owns the state of section 16.4 for every CPU: the Service bound to a channel end on the first `Service.receive` or blocking `Channel.call`, the receivers parked on each CPU and the calls running on a donated scheduling context. Each operation — receive, startCall, reply, endCall, expire, threadExited, endpointClosed — runs with preemption off on the CPU whose scheduler state it is given, under the channel's lock. What one CPU holds only that CPU can undo, so teardown crosses processors as the service notification passed from CPU to CPU until the last one unbinds, and the kernel's timer expires due calls one pair at a time.
        """#)

        DocText(#"""
        Timer objects are likewise sharded per CPU: a timer joins the shard of the CPU that created it (the next one with room when that shard is full) and stays there, and each CPU programs its architectural timer for its own shard's next deadline, which is one atomic load. When a call leaves a shard owing a fire sooner than before, the machine is told after the locks are dropped so that CPU programs its timer again. Section 32's per-process timer limit is counted as live objects charged to their creator in generation-keyed fixed accounts, so a reused member slot starts empty and a timer that outlived its creator can never consume the next process's count.
        """#)

        DocText("Thread exit").docHeading(1).tocID("thread-exit")

        DocText(#"""
        A thread can die in three kinds of IPC state at once. It can be a receiver of a Service or the server of synchronous calls on donated scheduling contexts; it can own the completion of asynchronous operations whose producer is another thread; and its direct-message area can still hold a request whose handles never reached its table. `KernelIPCThreadExit` is the production routing for the thread-exit path: the machine's CPU and propagation boundaries first run `KernelServiceSpace.threadExited`, then `KernelCallRouting.releaseCompletionOwner` detaches asynchronous completion ownership, and finally `KernelServiceAreas.discard` closes the fixed transit handles and releases a retained request. The order keeps scheduler-visible service state consistent before object references are dropped, so reusing the thread slot cannot inherit a server wait, a donation, a completion registration or a handle in transit.
        """#)

        DocText(#"""
        The cleanup is deliberately bounded by fixed state rather than by the number of channels, ports or services in the kernel: one CPU-local cancellation pass, the exiting thread's completion-owner chain and at most one 128-byte message area with four transit handles. Its report is explicit about composition: asynchronous-call routing without the fixed completion-lending table is not ownership cleanup that ran, while a composed table reports exactly how many of the exiting thread's registrations were released. `ServiceContextTests` exercises the composition end-to-end by leaving a direct request's gift handle untaken, running the production thread-exit routing and observing both that the caller's outstanding call ends and that the peer of the gift hears `PEER_CLOSED`; it also proves routing without lending is reported uncomposed and that two registered completion operations are released exactly once. `ServiceSpaceBenchmarkTests` measures the underlying exit with 16 and with 16,384 unrelated bound services and fails when the larger population costs more.
        """#)

        DocText("Ring execution in the kernel").docHeading(1).tocID("ring-execution")

        DocText(#"""
        `KernelRingPortContext` is the `Port.enter` context of a kernel with channels: the port context plus the channel context, user memory, retirement and page transfers the kernel gives `Channel.write` and `Channel.read`. The production object-ring backend composes the observer and timer spaces with injected channel, asynchronous-call and port-notification owners, using the notification owner's one machine context for timer work and port wakeups, so the native signal and timer behavior is not duplicated behind every machine. A wait or timer armed through a ring is an observer of the observer space or an arming of the timer space like one armed by system call, completing in the ring's own port and delivered, rearmed, cancelled and dropped with its port through the same reports.
        """#)

        DocText(#"""
        The calls outstanding on a channel end live in `KernelCallSpace`: an end holds a call table from a fixed pool only while it has calls in flight, so the pool is sized by the ends calling at once, not by the channels that exist, and the table is found from the end's index, never searched for. `KernelCallRouting` joins the space to the ports: every operation on a pair looks, before it lets go of the pair's lock, for a reply at the head of an end with calls outstanding and for an end that was shut, and the port-enter context carries out the call endings of its port. `AsyncCallBenchmarkTests` measures a call made, answered and collected with 16 and with 16,384 other channels and ports open, each of those channels with a call outstanding, and fails when the second costs more.
        """#)

        DocText(#"""
        The routing rule is about the channel mutation, not the system call that made it. A service response published by a `Channel.write` record of a submission ring is routed to the call it answers before the pair is unlocked, exactly as one written by the write system call is: a server whose replies are themselves ring writes — the natural shape of a ring-polled service — therefore completes its callers rather than stranding each response as ordinary queued input behind the write's own completion. The routing runs after the write operation's completion is finished rather than inside it, which keeps the port lock nesting one deep, and a ring-written message that is no live call's reply is left unread as the ordered input it is. Collection is the one place strict service error replies are decoded: an exact error shape at the head completes with the structured error and no result objects, independent of either response capacity, and handles a malformed service attached to it are destroyed unread with the transport message. `AsyncCallTests` pins both directions of the ring-write rule — a ring-written reply completing its call with its bytes delivered, and a stranger's reply-shaped message staying readable — and the polled-service variant proves the same completion reaches the ring of a service that never enters the kernel.
        """#)

        DocText(#"""
        A dedicated polling CPU uses that same channel ring context, but composing it has machine-specific pieces: the polling thread runs in no user address space, while the parked channel operation must capture and write the submitting service's memory. `KernelRingChannelComposition` is the reusable production `RingPollChannels` implementation. Its `KernelRingPollComposition` supplies only the decisions IPC cannot make — user-memory access for the pinned process state, the copy-on-write transfer owner and the service's channel-buffer account — plus the kernel-wide channel space and optional call routing. The adapter then performs the structural wiring once: the polling thread's `KernelChannelContext`, the process's handle-retirement path, exact footprint charging for bytes the service queues through its rings, matching transfer ownership and identical asynchronous-call routing in both the channel namespace and ring context. The ring polling tests compose through this adapter rather than a duplicate test-only conformer, so their behavioral and scale evidence covers the production path a linked kernel uses; the copy-on-write cases also prove one prepared capture is consumed exactly once on success and released exactly once when channel validation refuses the write.
        """#)


        DocText("The machine's object-lifecycle routing").docHeading(1).tocID("lifecycle-routing")

        DocText(#"""
        Every kernel machine performs the same fan-out from its call-machine and port-machine hooks to the IPC object spaces: object destruction to the channel, port and timer spaces, handle-name invalidation to the port space's cancellation index, signal changes to the observer space, a port's rearm event to the observer that is evaluated again, operation cancellation to both the observer and timer spaces (each answers only its own operation kind, so exactly one acts), disarming to the observer space, and process termination to the polling space's revocation. `KernelObjectLifecycle` is that routing as production composition, in the same way as `KernelObjectRingBackend` is the production ring backend: a kernel machine constructs it once over its pinned spaces and forwards each hook to it, so a composition cannot wire half the rules or wire them differently. It introduces no lock ordering of its own — each method takes only the locks the space already takes for the same hook — and keeps no table, so the spaces it fans out to carry the scale benchmarks. Asynchronous channel calls are deliberately not routed through cancellation: theirs is parked on the port as work a thread of the caller carries out.
        """#)

        DocText(#"""
        The kernel test suite's host machine routes through it, so every behavioral test of the spaces is also a test of the routing. `LifecycleRoutingTests` pins what the suites do not isolate: a foreign object is refused by destruction routing, `Port.cancel` reaches exactly the operation's owner when observers and timers share a port, and termination revokes a dead service's polling grant — or nothing, in a kernel without dedicated polling.
        """#)

        DocText("Validation").docHeading(1).tocID("validation")

        DocText(#"""
        `kernel/check-embedded.sh` compiles `TarwinIPCKernel` and every kernel module it joins for the three targets as allocation-free Embedded Swift and additionally holds the module itself to the section 8.1 kernel profile. Every space has a behavioral test suite and a scale benchmark in `TarwinIPCKernelTests`, and the conformance guest runs the `ipc.channel`, `ipc.port`, `ipc.ring`, `ipc.call`, `ipc.cancel` and `ipc.peer-death` cases against the kernel packages directly on the aarch64, x64 and rv64 emulator machines:
        """#)

        DocCode(#"""
        cd kernel
        sh check-embedded.sh
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.ChannelSpaceTests'
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.AsyncCallTests'
        """#, language: "sh")
    }
}
