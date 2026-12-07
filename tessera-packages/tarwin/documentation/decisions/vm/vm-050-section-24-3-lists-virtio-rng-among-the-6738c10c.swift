import DocKit

/// DocKit conversion of `VM-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-050 — Section 24.3 lists virtio-rng among the devices and does not say which machines have…", path: "tarwin/decisions/vm/vm-050-section-24-3-lists-virtio-rng-among-the-6738c10c")
enum DecisionVM050Section243ListsVirtioRng6738C10C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.3 lists virtio-rng among the devices and does not say which machines have one or how much a request may take. Every machine `HostMachine` (`tvmm/Sources/TVMMLinux/HostMachine.swift`) composes has one `VirtioRNG`, in PCI slot 30 (disks have slots 2 to 29, so a machine holds at most 28; the network device keeps slot 31): a guest needs entropy whatever else it was configured with, and a device that is always there keeps the machine's shape, and so its snapshots, independent of an option. Its bytes are the host's (`getrandom` without waiting, `EntropySource` in `Hosts.swift`); one request is given at most 4096 bytes and a guest that wants more asks again, so a guest cannot make the monitor hold or copy more than that for one buffer. While the host's source is unseeded the request stays posted and a thread waits for the seed, then resumes the queue; the guest is never given bytes that are not entropy. The device holds nothing between requests, so its stopped-state record (§24.4) is where its queue stands; a request posted before a snapshot is answered after the restore. Snapshots written by an earlier tvmm, whose machines had no such function, are refused as records of another machine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §24.3, §24.4
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1915, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
