import DocKit

/// Conceptual architecture of updates without a kernel change for
/// specification section 29.2.
@DocPage(title: "Tarwin live activation", path: "tarwin/update/live-activation")
enum LiveActivationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A train can activate without reboot only when its signed record proves that neither the kernel image nor the LibTessera system-call table changes. The train's previous-train comparison is publication evidence, but the decisive comparison is cryptographic: the running kernel digest and running table digest must equal the manifest's values. A system that skipped intervening trains can therefore still activate live when those two facts are identical, while a mislabeled or mixed train cannot.
        """#)

        DocText("Snapshot table").docHeading(1).tocID("snapshot-table")

        DocText(#"""
        `LiveSnapshots` is the process-oriented ownership table. Every process holds a generation-checked binding to the system snapshot it started from. Activating a new root makes that root current; processes already running keep their old binding until they exit or launch again. A superseded snapshot is retired exactly when its last binding is released. The table is fixed-size because kernel activation cannot allocate while services and process control are in motion.
        """#)

        DocText(#"""
        One root has at most one entry. If a later train carries the same system image again, activation makes the existing entry current rather than duplicating identical bits and stranding the processes already running them. This preserves the specification's process-oriented retirement rule while allowing roll-forward reversion of content.
        """#)

        DocText("Measurement before mount").docHeading(1).tocID("measurement")

        DocText(#"""
        Activation never mounts an unmeasured system image. `LiveSystemImages` finds the slot volume whose anchor publishes the requested root and opens TRFS's measured system mount. TRFS first proves the snapshot head and then invokes the measurement step, which extends PCR 11 through the kernel's update measurement state and publishes the event log record. Only a successful measured mount becomes visible to the snapshot table. If no volume publishes the root, nothing is measured.
        """#)

        DocText(#"""
        Measurement is intentionally one-way. A failure after PCR extension cannot be erased, so activation reports that reboot is required rather than pretending the measurement log again describes the running software. Rebooting into the armed slot restores agreement between measurements and execution.
        """#)

        DocText("Service restart").docHeading(1).tocID("service-restart")

        DocText(#"""
        `SystemServiceRestart` implements the service half of activation. Services stop in reverse start order and start in start order through the system service manager's process control. Every service is asked even after another fails: independence is preserved rather than letting one broken service freeze the machine in a half-shut-down state. A service that refuses to stop keeps its old binding and process. One that stops releases its old binding before being started again, because holding it would pin the old snapshot forever; one that does not come back remains stopped rather than being resurrected against the wrong image.
        """#)

        DocText(#"""
        Failure is truthful. Activation has already measured and changed the current snapshot, so a partial service restart is not rolled back or hidden. It is reported as reboot required. Retired snapshots reported by the service manager are unmounted when no process binding remains; ordinary process exits use the same release path. `LiveSystemImages` keeps one transient mount slot beyond the logical table so a full table with an unused current image can measure and mount its replacement before retirement.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("composition-boundary")

        DocText(#"""
        The update package owns ordering, measurement, snapshot ownership and fixed-memory accounting. It deliberately does not invent process creation, service supervision or file-service namespace policy. Those systems call the boundary operations: bind a new process, release an exiting process, restart services and lend a mounted snapshot. Until those callers are composed in a booted kernel, live activation is validated package mechanism rather than production fleet behavior.
        """#)
    }
}
