import DocKit

/// Conceptual overview of Tarwin's inter-process communication subsystem:
/// channels, ports and port rings, synchronous calls with direct switch and
/// scheduling-context donation, large copy-on-write messages and the
/// kernel-started services, together with the shape of the packages that
/// implement them and the evidence each validation surface provides.
///
/// This page is the DocKit form of the conceptual material in
/// `tessera-packages/tarwin/tarwin-ipc/README.md`. The markdown original
/// remains beside the package until the DocKit pipeline renders this tree
/// end-to-end; do not delete it yet.
@DocPage(title: "Tarwin IPC", path: "tarwin/ipc")
enum IPCOverview {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's inter-process communication implements sections 10.5 and 16 of the Tarwin specification: bidirectional message channels, completion ports with optional shared-memory rings, synchronous service calls with a direct same-CPU switch and exact scheduling-context donation, copy-on-write transfer of large page-aligned messages, and the signal and timer observers that complete on a port. The choices the specification leaves open are the `IP-` rows of the implementation decision ledger.
        """#)

        DocText(#"""
        Everything in the subsystem is Embedded Swift with no heap allocation. Each table works in storage its owner supplies and charges for, finds entries through hash chains kept in the slots themselves and never scans its slots. Every table operation has a scale benchmark beside its tests: equal batches of the operation run with few and with many unrelated entries loaded, and the benchmark fails when late batches cost more than early ones. An operation whose cost grows with the number of channels, ports, timers or observers in the system is a defect, however correct its results.
        """#)

        DocText("The packages").docHeading(1).tocID("packages")

        DocText(#"""
        The subsystem is five packages, layered so that no package depends on the scheduler or the memory manager:
        """#)

        DocText(#"""
        `tarwin-ipc` is the portable core. Its `TarwinIPC` target holds the port ring layout and parsing, the completion port, submissions, the service-call state machine, service transactions, the asynchronous `Channel.call` table and the directory of ring ports a dedicated CPU polls; it depends on no scheduler. `TarwinIPCChannels` holds the channel queue and channel pair, copy-on-write transfers and the synchronous call path: receivers parked in `Service.receive`, the direct switch, active calls with their deadlines, and queued calls and port waits that lend their scheduling class. `TarwinIPCObservers` is the system-call layer over both: the `Port.*` calls and ring execution, the dedicated polling CPU's pass, signal observers, timer objects, the `Service.*` calls, asynchronous `Object.wait` and the `Channel.call` system call in its asynchronous and blocking forms. `TarwinIPCRoundTrip` is the section 34.2 round-trip workload, written against three system calls and a clock so the same loops run over LibTessera on a device and over the kernel's service context in tests.
        """#)

        DocText(#"""
        `tarwin-ipc/kernel` (`TarwinIPCKernel`) owns channel, port, observer, service and timer objects in the native kernel: fixed pools in storage the composition pins at boot, objects found by header address arithmetic and by generation-checked koid indexes, deferred close settlement and slot reclamation after the object space's read epoch. It is a package of its own because the kernel call context it joins depends on the portable core.
        """#)

        DocText(#"""
        `tarwin-ipc/large` (`TarwinIPCLarge`) is the memory manager's side of copy-on-write message transfer: payload planning, the capture geometry of page-aligned payloads, kernel memory serialization and the precapture boundary that lets a sleeping capture be prepared before the commit work of a synchronous operation. `tarwin-ipc/ring-memory` (`TarwinIPCMemory`) is the memory manager's side of a ring-backed port: pinning a Memory object range and mapping its frames as one run of kernel bytes for the port's whole life. `tarwin-ipc/services` (`TarwinIPCServices`) is the service machinery: the fixed registry of kernel-started services, the wiring that orders them and attributes their deaths, the privileged write of the one Startup message a bootstrap channel ever carries, and the production synchronous server loop that validates requests and uses the fused reply-and-receive operation.
        """#)

        DocText("One operation, one implementation").docHeading(1).tocID("one-operation")

        DocText(#"""
        The subsystem's central structural rule is that each operation has exactly one implementation however it is entered. A `Channel.call` submitted as a system call, written as a record to a port's submission ring or begun in its blocking form runs the same executor; a signal wait armed by `Object.waitAsync` and one armed through a ring are the same observer of the same observer space, delivered, rearmed, cancelled and dropped through the same reports. The two entries cannot drift apart because there is nothing to drift: one decoder serves the register form and the ring parameter block, and the operand validation is one rule in both.
        """#)

        DocText(#"""
        The same rule binds the scheduler boundary. The scheduler is reached only through the three protocols of `DirectSwitch.swift`: opaque receiver and donation tokens, atomic message delivery callbacks, withdrawal before use, reply and revocation. One composition-edge file conforms the production scheduler's CPU to them, so kernels use the audited direct switch rather than a parallel implementation, while the tests run the same state machine on a harness that checks only the ordering rules of the boundary.
        """#)

        DocText("Fixed storage and exact ownership").docHeading(1).tocID("fixed-storage")

        DocText(#"""
        Every fixed-slot table chooses a chain's home slot by split-mixing the key and taking the high half of the product with the slot count, never by a remainder; the mapping is defined for any positive slot count, so table storage stays whatever size its owner charges for. Exact stored keys remain authoritative after bucketing, so the choice of reduction cannot change any observable result. A synchronous round trip touches about a dozen chains across the waiter, active-call and transaction tables, and the multiply-high reduction keeps a 64-bit division off each.
        """#)

        DocText(#"""
        Ownership is exact everywhere a message or operation can end. Closing a channel end asserts `PEER_CLOSED` on the peer and fails its pending calls with `PeerClosed`; a caller's deadline cancels its call and the server's reply to a cancelled call is discarded; closing, replacing or transferring a handle name cancels the asynchronous operations started through it, while an operation started through a duplicate or another process's same-numbered name is untouched. What one CPU holds only that CPU can undo: teardown of a service binding crosses CPUs as a notification passed along until the last CPU unbinds.
        """#)

        DocText("Evidence and its limits").docHeading(1).tocID("evidence")

        DocText(#"""
        Host-side Swift tests exercise the state machines, wire formats and package composition; they never prove by themselves that a Tarwin kernel booted or that a round trip meets its reference-device budget. The embedded compile gates compile the package and the kernel modules it joins as freestanding Embedded Swift with allocation disabled for aarch64, x86-64 and rv64; a change that type-checks on the host but cannot enter the kernel image fails there. Scale benchmarks prove the fixed-cost discipline of each table; `DirectSwitchBenchmarkTests` measures the section 16.4 round trip both through the production scheduler boundary and through a CPU that keeps only the boundary's ordering facts, so the IPC state machine's share of the budget is recorded separately from the scheduler's.
        """#)

        DocText(#"""
        Benchmark figures are meaningful only with cross-module optimization. The kernel image is Embedded Swift, which always specializes the generic tables; a host release build specializes them only with cross-module optimization, and without it the figures are several times higher and say nothing about the kernel:
        """#)

        DocCode(#"""
        nice -n 10 swift test -c release -j 2 \
          -Xswiftc -enable-testing -Xswiftc -cross-module-optimization \
          --filter 'TarwinIPCTests\.DirectSwitchBenchmarkTests'
        """#, language: "sh")

        DocText("The subsystem pages").docHeading(1).tocID("pages")

        DocText(#"""
        `tarwin/ipc/channels` — channels: the wire format, bounded queues, backpressure and signals, copy-on-write transfer, handle movement and the charging of queued bytes to their writer.
        """#)

        DocText(#"""
        `tarwin/ipc/ports-and-rings` — completion ports and rings: the ring wire protocol, submission execution, the asynchronous-call table, parked channel work and dedicated polling CPUs.
        """#)

        DocText(#"""
        `tarwin/ipc/synchronous-calls` — synchronous calls: Service binding, the direct switch and scheduling-context donation, the blocking and asynchronous forms of `Channel.call`, deadlines, cancellation and class lending through the wait-propagation graph.
        """#)

        DocText(#"""
        `tarwin/ipc/large-messages` — large messages: payload planning, copy-on-write page geometry, memory serialization and the precapture boundary of a sleeping capture prepared before the commit.
        """#)

        DocText(#"""
        `tarwin/ipc/services` — kernel-started services: the boot registry, wiring validation, startup endpoint consumption and the transactional ownership of each failure edge.
        """#)

        DocText(#"""
        `tarwin/ipc/kernel` — the kernel composition: the fixed object pools, deferred close and reclamation, the per-CPU service space, ring execution contexts and the settlement discipline of the timer tick.
        """#)

        DocText(#"""
        `tarwin/ipc/observers` — signal observers, timer objects and port completion: the observer lists of section 9.6, sharded timer tables, system sleep and the cancellation paths of closing names.
        """#)

        DocText(#"""
        `tarwin/ipc/round-trip` — the section 34.2 round-trip gate: the workload both systems run, what the Linux comparator measures and why a development host's figures are never gate results.
        """#)
    }
}
