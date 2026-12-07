import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-block/qos/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-block/qos — TarwinBlockQos", path: "tarwin/block/qos/operator-contract")
enum TarwinBlockQosOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Block-layer I/O QoS enforcement (Tarwin section 20.2): the part of the
        section the scheduler cannot do, because the scheduler takes a command's
        class as given. Who may put which class on a command is decided here, where
        the thread and its job are known.

        Run filtered package tests on the host. `QosScaleBenchmarkTests` is the
        constant-time submission-path benchmark; `sh check-embedded.sh` is an
        Embedded Swift object-only check of the module without heap allocation for
        the three kernel targets. Neither demonstrates a booted Tarwin kernel.
        """#)

        DocText("What enforcement is").docHeading(1).tocID("what-enforcement-is")

        DocMarkdown(#"""
        Section 20.2 queues requests by the issuing thread's QoS. The wire carries
        a class byte and the scheduler dispatches by it, so the whole of the
        section's bypass, throttle and latency target stands on one question: the
        class on the command is the truth about the thread and its job, not a
        number the work's owner chose. Enforcement is answering that question at
        the one place the class is chosen:

        - `BlockQosThreading` is what a device owner needs from the kernel
          composition: one atomic `BlockQosThreadReport` of the running thread's
          effective class (boosts of inheritance and donation included — the work
          is then the waiter's, ST-058) and the I/O ceiling of its job
          (section 11.1). The pair is read at submission, never cached, because
          donation changes the effective class while the thread runs; it is one
          snapshot because a class and ceiling read at different moments need
          never have coexisted. Reporting takes mutable access to the composition
          adapter because producing the current class can first fold scheduler
          accounting or inheritance into the running thread's state. It also lets
          Embedded Swift borrow inline machine slots in place; a safe move-only
          adapter must not have to drop that accounting or reproduce it through
          unsafe interior state.
        - `BlockQosIssuer.issuerClass` is the resolution `TrfsBlockLink.issuer()`
          reports for the kernel's own block client: the thread's effective class
          lowered to the job ceiling, nil where no thread exists (the boot path),
          so the command then carries the volume link's class. The ceiling is
          applied here, not audited afterwards: no path from a thread of a capped
          job to a command above the ceiling exists.
        - `BlockQosEnforcement.stampedClass` is the rule for kernel-mediated
          client work (the completion-port path). The stamped class is the
          authenticated thread class under the job ceiling, further lowered to any
          class the client asked for. Asking higher changes nothing — a byte the
          client wrote is never evidence of a class its job does not allow. Asking
          lower is real: a file-system server or virtual machine monitor is one
          thread doing the I/O of many tenants, and per-request lowering is what
          keeps a background tenant's I/O inside the Background throttle without
          spending a thread per class (ST-087).
        - `BlockQosCommands.issued` and `.stamped` apply those decisions to the
          whole command being submitted. The command's operation, address, length,
          hardware queue and zone action are rebuilt unchanged; enforcement touches
          only the class. Client stamping takes an explicit optional request: a
          boundary with a no-preference state never mistakes wire padding for a
          request to lower the work.
        - `BlockQosSubmission.issued` and `.stamped` finish that chain at the
          scheduler: resolving the class and enqueueing the resolved command are
          one operation, so an integration cannot stamp one command and submit
          another. The port-boundary overload of `.stamped` submits through
          `PortBlockQueue`, so exactly the stamped command receives both the
          scheduler slot and its completion-port reservation, with the submitter's
          operation-handle owner carried into that reservation when the boundary
          has one. The threadless cases are explicit at the same boundary: kernel
          work keeps the volume link's
          class, while an unauthenticated threadless client boundary enqueues no
          command and reserves no port credit.
        - `blockClassIsForeground`, `blockClassIsLow` and
          `blockClassIsBandwidthShared` are the section's class partitions in code:
          UserInitiated and above bypass, Utility and Background are the bypassed
          low classes, and Background alone is the bandwidth-share class. The
          distinction matters: Utility is admission-limited for the interactive
          latency target but is not put under the Background bandwidth throttle.
        - `BlockQosProcessCeilings` is the production fixed-capacity projection of
          live process I/O ceilings. Lifecycle publication writes the inherited job
          ceiling by process object ID, updates it in place when policy narrows or
          loosens, and removes exactly that generation at teardown; admission,
          update, removal and lookup all work through fixed hash buckets in
          caller-pinned storage rather than scanning jobs, processes or submission
          history. A publication whose terminating bit is set unauthenticates new
          mediated client work immediately: a condemned process must not look like
          ordinary runnable level state while teardown is still draining. The bit
          is one-way until the exact removal, because a terminate standing never
          returns to run. Fixed-capacity refusal of a new projection sets `didOverflow`
          as permanent boot-capacity evidence: lifecycle's consumer publication has no
          failure result, so the fact must not disappear into a dropped Boolean.
          `BlockQosProcessThreading` joins that projection to the
          composition's atomic execution snapshot (`BlockQosExecutionContext`: the
          running thread's effective class and process identity) and is the
          production `BlockQosThreading` adapter. It reads both sides fresh at every
          submission; a missing execution report, a missing ceiling projection or a
          terminating projection is no authenticated thread report, never an
          invented default ceiling.

        Out-of-scale thread reports clamp to the top of the scale rather than
        wrapping into a low class or faulting submission; the ceiling then applies
        as always. The enforcement path allocates nothing: every answer is a
        function of the machine's state at the moment of submission, and the only
        stateful projection is fixed caller-pinned process-ceiling storage.

        `lifecycle-consumer` (`TarwinBlockQosLifecycle`) is the lifecycle-worker edge:
        its fanout consumer publishes each scheduler/I/O policy and exact process
        removal both to this block projection and to the composition's downstream
        lifecycle consumer, normally the shared scheduler/I/O policy projection.

        `kernel` (`TarwinBlockQosKernel`) binds that projection to the native
        kernel. `BlockQosKernelExecution` reads the running thread's effective class
        under the scheduler lock and translates the scheduler's internal numbering —
        whose zero is the idle context — into the six-class ABI scale enforcement
        uses. `BlockQosProcessThreading.apply(standing:process:)` publishes the I/O
        rank of a job-tree standing under the process object's KOID, with a
        terminating gate unauthenticating new mediated work immediately, and
        `applyStanding(of:tasks:)` is the lifecycle-kick consumer that rereads the
        standing outside the job-tree lock. The composing kernel still chooses where
        that lock order permits block submission to enter the scheduler and removes
        the exact process projection at teardown.
        """#)

        DocText("Boundary").docHeading(1).tocID("boundary")

        DocMarkdown(#"""
        The package depends on `tarwin-block` for the queue types, class mapping
        and wire enums, on `TarwinIPC` for the operation-handle owner identity,
        and on `TarwinIoCompletion` for the completion-port protocol the port
        boundary already defines. It does not depend on the
        kernel's thread scheduler, job objects or a concrete port implementation:
        the composition implements `BlockQosThreading` over its scheduler and job
        tree and supplies the `IoPorts` implementation it already serializes. Both
        protocols accept move-only adapters because those implementations usually
        live inside the machine's lock hierarchy; the threading report is read
        through the same exclusive mutable access rather than pretending scheduler
        accounting is a copyable, side-effect-free snapshot.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
