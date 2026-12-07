import DocKit

/// DocKit conversion of `IP-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-049 — Receivers parked in Service.receive are additionally recorded in one machine-wide…", path: "tarwin/decisions/ip/ip-049-receivers-parked-in-service-receive-are-additionally-2d52bca9")
enum DecisionIP049ReceiversParkedInServiceReceiveAre2D52BCA9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Receivers parked in `Service.receive` are additionally recorded in one machine-wide `ServiceParking` directory: fixed slots keyed by (Service koid, CPU index) with a parked-receiver count, indexed by embedded hash chains for the exact pair and for the service alone, and serialized by the service lock. Every per-CPU `ServiceWaiters` transition has a `parking:` form that mirrors it there in the same critical section. A request committed to a bound service end's queue reports who must wake a receiver: a local receiver is withdrawn at once; when the only parked receivers are on other CPUs the result names one such CPU, the writer sends it the cross-CPU service-wake notification, and that CPU withdraws one of its own receivers under the service lock (a notification that finds nobody parked is a no-op). Direct switch stays same-CPU only; a remote receiver is never switched to. A full directory refuses `Service.receive` before the thread parks.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 requires the direct switch only when caller and server are on one CPU and says nothing about a server parked on another. The scheduler's receive token is CPU-local, so only the owning CPU can withdraw it; with per-CPU registries alone a call from a different CPU queued its request and woke nobody, leaving the server asleep behind it until an unrelated wake (a lost wake-up, the unsafe outcome). A directory by service makes the lookup cost independent of CPU count and of unrelated parked services, instead of probing every CPU's registry on each queued request; counting per (service, CPU) keeps it exact with bounded storage, and refusing before parking means a full directory can never hide a sleeper.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1779, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
