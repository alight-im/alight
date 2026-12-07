import DocKit

/// DocKit conversion of `ST-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-087 — The class on a kernel-mediated client block command is the kernel's decision, stamped…", path: "tarwin/decisions/st/st-087-the-class-on-a-kernel-mediated-client-block-d670860e")
enum DecisionST087TheClassOnAKernelMediatedD670860E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The class on a kernel-mediated client block command is the kernel's decision, stamped where the command is made (`tarwin-block/qos`, `TarwinBlockQos`): `BlockQosEnforcement.stampedClass` derives it from the authenticated submitting thread's effective class under its job's I/O ceiling, further lowered to any class the client asked for. Asking higher changes nothing; asking lower is honored, so one server thread can do the I/O of tenants of different importances without spending a thread per class. `BlockQosThreading` is the kernel composition's atomic snapshot of the two numbers — the effective class, boosts of inheritance and donation included, and the job ceiling in one `BlockQosThreadReport`, never two independent reads that could combine moments neither of which authorized the result. It is read at submission through mutable exclusive access because producing the current class may first fold scheduler accounting or inheritance into the running thread and because Embedded Swift mutating reads borrow inline machine slots in place; a nonmutating interface would force a safe move-only adapter to drop that accounting, copy machine state or use unsafe interior mutation. `BlockQosIssuer.issuerClass` is the same resolution for the kernel's own client, nil where no thread exists. `BlockQosCommands.issued` and `.stamped` apply the two resolutions to the whole command being submitted, preserving its operation shape and replacing only its class; `BlockQosSubmission.issued` and `.stamped` then make stamping and scheduler enqueueing one operation, so an integration cannot stamp one command and submit another; the `PortBlockQueue` overload gives exactly the stamped command its scheduler slot and completion-port reservation together. Kernel work keeps the volume link's class where no thread exists, while a threadless client boundary enqueues no command and reserves no port credit. Out-of-scale thread reports clamp to the top of the scale rather than wrapping or faulting submission.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20.2 queues requests by the issuing thread's QoS but is silent on how a command's class is chosen for kernel-mediated client work and on whether a client may pick a class itself. A client-written class byte would let any client stamp everything UserInteractive, voiding the section's bypass, throttle and latency target, so enforcement derives the class at the boundary; per-request lowering is the one safe degree of freedom because it can only move work into more-throttled classes. The spec is also silent on malformed scale values; clamping keeps enforcement total without inventing a class above the most urgent the scheduler knows. Tests: `tarwin-block/qos` `ResolutionTests`, `CommandEnforcementTests` (whole-command shape preservation and threadless behavior), `SchedulerIntegrationTests` (the stamped class, not the request, reaching the scheduler's bypass and admission), `SubmissionTests` (stamping and enqueueing as one operation, including an instrumented mutable report reread at each submission), `PortSubmissionTests` (the stamped command and its completion reservation as one operation) and `QosScaleBenchmarkTests` (constant-time stamping over submission history).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2887, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
