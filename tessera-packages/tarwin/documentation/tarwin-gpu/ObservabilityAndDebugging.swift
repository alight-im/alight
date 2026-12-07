import DocKit

/// Conceptual documentation for GPU fault reporting, performance counters,
/// logging, capture, protected output and program-scoped shader debugging
/// (Tarwin.md section 22.10).
///
/// This page carries the concepts; the exact API contracts are inline on
/// `KMetalFaultReport`, `KMetalCounterTable`, `KMetalLogControl`,
/// `KMetalCaptureTable`, `KMetalOutputProtection` and
/// `KMetalShaderDebugTable`.
@DocPage(title: "GPU observability and debugging", path: "tarwin/gpu/observability")
enum GpuObservabilityGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Observability is evidence with an ownership boundary. A GPU driver must make faults, performance, capture and debugging understandable without turning those mechanisms into a second memory-access path. The rule that connects every surface in this page is narrowness: the report, counter, log record, capture or debug session names exactly the context and epoch it is about, carries no other client's payload, and dies or closes to new use when that epoch ends.
        """#)

        DocText("Faults have the smallest honest scope").docHeading(1).tocID("faults")

        DocText(#"""
        A memory fault, command error, firmware fault or hang is reported at the narrowest scope the hardware honestly knows: command, queue, context, engine or device. Widening a fault is safer than pretending precision, but narrowing it without evidence would let a driver retry or reuse memory whose state is uncertain. The report carries the adapter, the context and queue where known, the fault kind, the address class and whether recovery is possible. It never carries another client's command bytes, pixels or memory.
        """#)

        DocText(#"""
        Recovery follows the same evidence discipline. Exact reconstruction can produce a reset indication; otherwise the context is lost. Outstanding timelines are completed or failed exactly once, affected memory is quarantined while device, CPU, scanout, compositor and debug references drain, and replacement work happens only under a fresh epoch. An indeterminate submission is never retried in place, because repeating it could make one execution look like two or make a memory owner reuse bytes the device still names.
        """#)

        DocText(#"""
        The order of a recovery is a composition property, not a family preference. `KMetalRecoveryCoordinator` is the family-independent owner of that order: quarantine, exact timeline failure, the three drains, indication and rebind run in that one sequence, and a drain stage whose evidence once completed is never polled again. The driver service registers each execution the engine admits into fixed storage chained by context and engine, so a recovery fails exactly the live work of its scope — no unaffected execution is touched, no affected one escapes, and the cost is proportional to the affected work rather than to retired history. Positively completed work is truthfully distinguished from work the recovery itself failed: only the latter carries quarantined references that the rebind waits for. Escalation from context to engine to device recovery only widens, work already failed is never failed again, and a device removal is terminal: the drains and indications still run, but no fresh epoch ever follows. Clients always learn the reset or loss before the replacement epoch accepts their work; a client that closes first withdraws its own obligation because there is no one left to tell.
        """#)

        DocText(#"""
        Engine and whole-device recovery have a second boundary: the adapter epoch itself. `KMetalAdapterRecoveryComposition` binds the coordinator to `KMetalAdapterEpoch` without merging their responsibilities. Beginning such a recovery first proves that both owners would accept the transition, then closes epoch admission before failure evidence can race new work. Escalation cannot widen the recovery while leaving clients with a softer truth: absent exact reconstruction evidence the epoch's reset indication becomes a new loss-indication generation before the wider recovery proceeds. Indication reconciliation is accepted only at the indication stage and only when the epoch owner's pending count is zero, so one early hook call cannot overtake GPU, CPU or scanout drains. Rebind requires the coordinator's rebind stage, no outstanding recovery-failed execution drain, no pending client indication and strictly advancing replacement facts. Finishing removal never reopens the dead device: a replacement device is a fresh composition, not the terminal owner being reused.
        """#)

        DocText("Counters are device resources").docHeading(1).tocID("counters")

        DocText(#"""
        A hardware performance counter is not a number copied into a client-readable struct. It is a device resource with one holder at a time. A context-scoped counter may open only when the hardware isolates per-context attribution exactly. Without that hardware fact the word "context" would be a lie: the counter would include other clients' work. Every open and every read also repeats the live performance-operation and process-entitlement composition; an open counter is not continuing authority after a job ceiling tightens. An adapter-wide counter can reveal every client's activity, so opening and each read require the driver's fresh proof of the broader profiling authority rather than treating the first open as a capability.
        """#)

        DocText(#"""
        The driver table stores no counter value; the device is the counter. Closing a hold or ending a context resets the hardware before the counter can be opened again. If the device cannot prove that reset, the counter leaves the registry instead of becoming a channel through which one client reads another client's work. Only later explicit registration with fresh trusted hardware evidence brings the family counter back. Family-number lookup is indexed rather than a scan of every registered counter, and dead entries are replaced in place so reset failures do not accumulate lookup cost across history. This is why counter lifetime is a security rule rather than a convenience API, and why its implementation cost is part of the contract rather than an afterthought.
        """#)

        DocText("Logging is ordered and cheap when disabled").docHeading(1).tocID("logging")

        DocText(#"""
        Driver logging is controlled by ordered subsystem, category and level rules. The first matching live rule wins, a point with no match is disabled, and removal leaves a hole rather than reordering the meaning of later rules. Rule changes resolve registered points into one decision byte per point. In the steady state a disabled point costs that comparison before formatting, allocation, IPC or a lock. The cost matters because observability must not make the driver less predictable under memory pressure or attack.
        """#)

        DocText(#"""
        The control plane stores no message text, command payload, pixels or backing memory. Those bytes belong to the redacted emission path, which must apply the same process and protection boundaries as capture. A log system that formats first and filters later is both a performance bug and a disclosure hazard: it does work the decision already forbade and may move private bytes across a boundary before discovering they were not publishable.
        """#)

        DocText("Capture records only the capturing context").docHeading(1).tocID("capture")

        DocText(#"""
        Frame capture is bound to one live context's exact process, context and epoch. It records the validated private command copies of committed, unfinished batches in submission order. Work from another context is not filtered after copying; it is refused before recording. Payload capture is narrower still: the byte extent must resolve as device-read memory of the same context, and protected memory has no capture path at all. Saturating fixed storage marks the capture as an honest prefix rather than silently dropping the middle of a stream.
        """#)

        DocText(#"""
        Capture lifetime is deliberately asymmetric. An ended epoch stops new recording because later work is not evidence of the old context, but already captured records remain readable until the session ends. That separation preserves diagnosis without extending authority: the capture is a frozen record of work that was admitted, not a continuing channel into the context.
        """#)

        DocText("Protected output is negotiated end to end").docHeading(1).tocID("protected-output")

        DocText(#"""
        Protected content requires a protected context, protected memory and a protected display path as one composition. The connector state is ordered evidence: disconnected, unprotected, authenticating or protected at a nonzero level. A frame is admitted only when the current state completes the content's required level. If protection weakens before publication, the device never sees the source and the frame's timeline fails explicitly. If it weakens after publication, the family backend must fail the frame when plaintext presentation cannot be ruled out.
        """#)

        DocText(#"""
        Protection is also a memory-lifetime rule. Protected memory has no unprotected CPU-readable, compression, swap, capture or debugging path. It is not enough to filter pixels at presentation time, because a side path that exposes the same bytes would make the protected display negotiation meaningless.
        """#)

        DocText("Shader debugging is program-scoped").docHeading(1).tocID("shader-debugging")

        DocText(#"""
        Shader debugging exists only inside a narrow triangle of proofs: the verified binary was built with debug information, it resolves as a live program of the target context and epoch, and the requesting process or tool has current inspection authority. Render or compute entitlement authorizes execution, not inspection; the owner or inspect right is the debugging authority. Authority is checked again on every state read and breakpoint operation. A session ticket is object identity, not continuing authority after a grant or job ceiling tightens.
        """#)

        DocText(#"""
        The debug surface is not memory readback. Debug state is a family-defined ordinal interface of one exact program, and a breakpoint is an aligned instruction offset inside that program's frozen verified bytes. There is no GPU address, buffer range or arbitrary byte-count operation. At most one session attaches to a program generation, and opening the session holds the program's memory so closing the client reference cannot make the frozen bytes reusable underneath the debugger.
        """#)

        DocText(#"""
        Teardown follows positive evidence. Closing a session or ending its context immediately disables further operations, then detaches the device before releasing the program use. If the device cannot prove detachment, the slot remains occupied but inactive rather than being reused with uncertain breakpoints, watchpoints or halted execution state. This conservative occupancy is intentional: losing one fixed debug slot is recoverable, while reusing uncertain debug controls could expose or disturb another client's execution.
        """#)

        DocText(#"""
        The family-independent driver core does not know Tarwin process or job types. The kernel bridge compares the kernel context and program proofs with the driver program table's frozen digest, byte count, operation class, engine and debug-information bit, then resolves the live kernel program through the inspection proof path and evaluates the kernel inspection rule again for every privileged operation. Closing and epoch-end teardown deliberately do not require inspection authority: losing a grant must stop disclosure, but must never prevent removal of breakpoints or halted device state.
        """#)

        DocText("Observability never widens authority").docHeading(1).tocID("authority")

        DocText(#"""
        The common failure mode across counters, logs, capture, protection and debugging is accidental capability amplification. A profiler becomes a memory oracle, a log point becomes an IPC channel, a capture becomes another client's frame buffer, or a debugger becomes arbitrary GPU readback. Tarwin's surfaces avoid that by construction: authority is queried at use, object identities are generationed and epoch-bound, protected bytes have no unprotected exit, and uncertainty blocks reuse rather than being renamed as success.
        """#)
    }
}
