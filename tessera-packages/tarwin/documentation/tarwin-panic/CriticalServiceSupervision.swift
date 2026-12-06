import DocKit

/// Conceptual architecture of system-critical service supervision and its
/// linked-kernel entry surface.
@DocPage(title: "Critical-service supervision", path: "tarwin/panic/critical-services")
enum CriticalServiceSupervision {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's third defence in section 30.2 is continuity of system-critical services. Some processes are not ordinary programs whose exit can be reported and forgotten: they carry kernel-facing state or obligations the machine cannot reconstruct. The supervisor, `tessera.init`, therefore has a contractual relationship with the kernel. It declares which service belongs to which process, the process lifecycle reports the loss of one of those processes, and the kernel panics when recovery is impossible or too slow.
        """#)

        DocText("The supervision contract").docHeading(1).tocID("contract")

        DocText(#"""
        `CriticalServiceTable` is the mechanism behind that contract. The supervisor is registered exactly once. Each service has one backing process and one outstanding replacement at a time. Losing a normal service process is recoverable and produces a restart request with a monotonic deadline. Losing the supervisor, losing a critical process that was never registered, hearing a valid restart failure from the supervisor or missing the replacement deadline is not recoverable inside the running system, so it escalates to the panic path.
        """#)

        DocText(#"""
        The crash-loop rule is deliberately part of the table rather than the supervisor. Restarting the same service repeatedly might keep a machine superficially alive while losing its work forever. The table therefore counts losses in a bounded time window and panics when the configured limit is crossed. Spaced isolated losses age out instead of accumulating forever.
        """#)

        DocText("Linked entries").docHeading(1).tocID("entries")

        DocText(#"""
        `TarwinCriticalEntry` turns that mechanism into fixed symbols a linked kernel can call without composing the table itself. Boot installs one table in pinned memory. Process management uses the registration and loss entries; the timer owner asks for the earliest deadline and invokes the poll entry when that deadline fires; the supervisor's failure report uses the restart-failure entry. The symbols are small because they are kernel boundary operations, not an IPC protocol.
        """#)

        DocText(#"""
        The module owns serialization. It masks interrupts before taking a short spin lock because a deadline timer interrupt must never re-enter on the processor already mutating the table. Restart publication is performed inside that critical section, so a replacement cannot overtake the notification that requested it. Panic escalation is deliberately performed after the table is unlocked: panic capture must never inherit the service table's lock, and the decision has already been made atomically.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("boundary")

        DocText(#"""
        The composition supplies interrupt masking, CPU relaxation and the leaf restart notification. The restart notification is not permission to block or allocate a message. It must write or publish the request through state the composition already owns and return. The supervisor can consume that state in process context later; the timer and process-loss paths remain bounded kernel operations.
        """#)

        DocText(#"""
        This package supplies and tests the serialized entries, while production wiring still belongs to the kernel composition: process creation must call the registration entries, process termination must report critical exits, and the timer owner must arm deadlines and poll them. That remaining integration is explicit evidence boundary rather than hidden behavior.
        """#)
    }
}
