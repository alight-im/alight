import DocKit

/// DocKit conversion of `VM-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-041 — The KVM-hosted Linux machine (tvmm/Sources/TVMMLinux/LinuxGuest.swift) is: 1 to 254…", path: "tarwin/decisions/vm/vm-041-the-kvm-hosted-linux-machine-tvmm-sources-tvmmlinux-e9699d4a")
enum DecisionVM041TheKvmHostedLinuxMachineTvmmE9699D4A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The KVM-hosted Linux machine (`tvmm/Sources/TVMMLinux/LinuxGuest.swift`) is: 1 to 254 vCPUs (VM-042); one RAM aperture from guest address 0 of 64 MiB up to the ECAM base at 0xE000_0000; ECAM at 0xE000_0000 and the PCI memory window after it up to 0xF000_0000; a virtio console in slot 1 bound to the host's descriptors; one virtio block device per `--volume` from slot 2, each a host file offered in whole 4 KiB blocks (read-only when the file cannot be opened for writing); power-control ports 0x600 (sleep control), 0x601 (status) and 0x604 (reset). It has no network device: `--net nat` or `tap` runs the guest without one and says so.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        These are the present limits of the hosted backend, recorded so they are not mistaken for the machine §24 specifies. Secondary x64 vCPUs need a start path in the runtime (INIT/SIPI is handled by the host kernel), RAM above the PCI windows needs a second aperture, and the network device needs a host binding; none is a limit of the device models.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1906, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
