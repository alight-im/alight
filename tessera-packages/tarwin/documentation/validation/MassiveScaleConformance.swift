import DocKit

/// Massive-scale sustained-population conformance evidence contract.
///
/// Converted from `tessera-packages/tarwin/conformance/scale/README.md`. The markdown original remains
/// canonical until the DocKit pipeline renders this tree end-to-end;
/// do not delete it yet.
@DocPage(title: "Tarwin massive-scale conformance", path: "tarwin/validation/massive-scale-conformance")
enum MassiveScaleConformance {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin §34 conformance evidence for the §32 populations *sustained* rather than boundary-admitted. The limits conformance suite in `tarwin/conformance/tests/LimitsConformanceTests` proves the boundaries are exact; this suite proves the kernel primitives stay correct while the full populations live at once:
        """#)

        DocText(#"""
        Table columns: Case — Population.
        """#)

        DocText(#"""
        Objects — Hundreds of thousands of live object headers with unique koids, exact reference/handle counting, per-object signals and churn; every allocated object kind at 2,048 instances per kind (61,440 live objects) behind handles in one table, exact kind lookup, wrong-type refusal, narrowed-right denial and exact teardown
        """#)

        DocText(#"""
        Handles — A default 65,536-slot table and a maximum 1,048,576-slot table filled to their exact populations, pinned through the epoch reader, closed and refilled with generation reuse exact, churned over tens of thousands of close/install cycles
        """#)

        DocText(#"""
        Channels — The maximum 65,536-message queue filled to the message count and 4 MiB payload bounds at once and drained in exact FIFO order; 64 maximum-size 65,536-byte messages exactly filling the payload budget with one-byte-over refusal moving nothing; the default 1,024-message queue filled and drained exactly; circular-buffer wraparound over 200,000 messages; varied-size framing at 8,192 messages
        """#)

        DocText(#"""
        Rings — Every power-of-two ring population from 64 through 65,536 filled and drained exactly; the maximum ring sustained full; index wraparound exact over 400,000 transfers
        """#)

        DocText(#"""
        Machine limits — The full 4,096-CPU placement board indexed through hotplug transitions; the full 64-node NUMA topology holding 4,096 CPUs with its complete distance matrix exact; 4,096 sparse memory descriptors spanning the 2^52-byte physical address limit carved into exact arena inventory
        """#)

        DocText(#"""
        Hypervisor limits — The full 64-guest process population admitted exactly with release/re-admission accounting; the full 512-vCPU machine population carrying independent creator binding, busy entry, cancellation, idle blocking, interrupt wakeups and latched exit state
        """#)

        DocText(#"""
        Ports — The maximum 65,536-slot completion port filled with pending operations, completed in reverse order, drained exactly once each; per-object submission order at full population; cancellation of half a full port by key; the maximum 65,536 pending user-packet credit population filled, drained and churned exactly
        """#)

        DocText(#"""
        Timers — The maximum 65,536-armed-timer process queue drained in exact deadline order; cancellation of half a full queue exact per key; arm/cancel/drain churn
        """#)

        DocText(#"""
        Threads — The per-process default 8,192 threads resident on one run queue, every one dispatched under EEVDF fairness with bounded dominance; removal never dispatched; sleep/wake churn; class precedence over thousands of background threads
        """#)

        DocText(#"""
        Threads at the maximum — The job-policy maximum of 65,536 threads per process resident on one run queue at once, all dispatched under fairness, half removed before dispatch and never run, sleep/wake exactness at 32,768
        """#)

        DocText(#"""
        Mappings — 4,096 live mappings in one user address space, every one resolving by lookup, unmap/remap reuse exact, refusal at full population clean; churn at 2,048
        """#)

        DocText(#"""
        Mappings at the maximum — The §32 maximum of 1,048,576 mappings in one address space sustained at once, lookup exact across the population, a quarter unmapped and remapped at exactly the vacated addresses, refusal clean at the exact boundary
        """#)

        DocText(#"""
        Processes — §32's system population of 1,048,576 processes accounted at once across 1,024 jobs, per-job and root-ceiling admission exact at the boundary, drain and repopulation leak-free; admission chains exact along a 256-deep tree
        """#)

        DocText(#"""
        Channel handles — The maximum 64 handles per message sustained across the default 1,024-message queue — 65,536 transfers in flight at once — sender consumption exact, untransferable and oversized batches moving nothing, the default queue filled and drained in order
        """#)

        DocText(#"""
        Memory objects — 4,096 memory objects live in one object space, creation shapes exact, destruction and generationed slot reuse exact, resize churn at 2,048, rolling create/destroy over 20,000 cycles
        """#)

        DocText(#"""
        Wait queues — 8,192 armed waits across 2,048 distinct addresses woken in exact per-key FIFO order; requeue of 3,072 waiters preserving order; timeout/cancellation completing each ticket exactly once at 4,096; object-signal waits waking only matching masks
        """#)

        DocText(#"""
        Connections — 2,000 channel pairs open at once, every one carrying verified round-trip traffic in both directions while the whole population stays open; 2,048 TCP connections simultaneously established and carrying verified independent traffic, 1,024 full client/server pairs exchanging in-flight traffic in both directions at once, and independent SYN retransmission across 1,024 more
        """#)

        DocText(#"""
        Service calls — 8,192 blocked callers admitted across 1,024 services with exact per-transaction lookup, capacity and duplicate refusal, end exactly once each; priority donation propagating interactive class through a 2,048-deep chain of nested calls; server exit detaching exactly its lends at 2,048
        """#)

        DocText(#"""
        Peer death — 1,024 pairs dying with handle-carrying traffic in flight: every in-flight grant retired exactly once (no leak, no double drop), the survivor's queued input drained exact, writes after death refused, mass death in both directions leaving no residue
        """#)

        DocText(#"""
        Probes — 4,096 attachments at exactly the 1,000,000-instruction worst-case budget admitted and detached, the first cost beyond it refused across the population; cost algebra bounded over 8,192 program shapes; the maximum 2^24-entry hash map filled, queried, refused beyond full and mutated in place exactly
        """#)

        DocText(#"""
        These are host component evidence over the production kernel primitives (`TarwinObject`, `TarwinIPC`, `TarwinSched`, `TarwinTime`, `TarwinMM`, `TarwinSync`, `TarwinArchHostedMachine`, `TarwinHV`, `TarwinTCP`, `TarwinProbe`); the on-target acceptance keys still require execution on Tarwin.
        """#)

        DocText(#"""
        Run with `swift test` in this directory, or one suite with `swift test --filter <test name>`. The host-suite runner wires the whole target as entry `scale.massive` in suite `scale`, so `--all` and `--suite scale` include the sustained-population evidence with the rest of the development harness rather than leaving it as a manual package run.
        """#)
    }
}
