import DocKit

/// DocKit conversion of `IP-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-070 — ServiceParking (the directory of parked receivers and, in a second instance, of donated…", path: "tarwin/decisions/ip/ip-070-serviceparking-the-directory-of-parked-receivers-and-in-7d979418")
enum DecisionIP070ServiceparkingTheDirectoryOfParkedReceivers7D979418 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ServiceParking` (the directory of parked receivers and, in a second instance, of donated calls, by (service, CPU)) and the per-CPU `ServiceWaiters` registry keep one entry per service in a service bucket chain, its leader, and hang the service's other entries (its other CPUs; its other parked receivers, newest first) off the leader through peer links. `ServiceParking.holder(service:except:)` answers one CPU other than the asking one that still holds an entry, in constant work once the service is found, and replaces the 64-bit CPU mask, so `KernelServiceSpace` takes any number of CPUs and a teardown is passed to whichever holder is found first.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §32 sets the limit at 4,096 CPUs; a mask of CPUs cannot name them, and a chain with one entry per (service, CPU) or per parked receiver made every service sharing a bucket with a widely served one pay for its CPUs or its pool. The order in which holders are visited does not matter: each does only its own share and the last unbinds.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1800, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
