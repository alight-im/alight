import DocKit

/// DocKit conversion of `VM-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-054 — Section 24.3 lists virtio-vsock (\"Stream and seqpacket\") and section 24.5 runs the…", path: "tarwin/decisions/vm/vm-054-section-24-3-lists-virtio-vsock-stream-and-fc07519c")
enum DecisionVM054Section243ListsVirtioVsockFC07519C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.3 lists virtio-vsock ("Stream and seqpacket") and section 24.5 runs the Android guest agent over a socket channel, but the device model was a packet transport whose host side, the switch that owns connections, did not exist, and no machine had the device. `TvmmVsockSwitch` (`TVMM/VsockSwitch.swift`) is that switch: it joins each guest stream connection to a host stream through `TvmmVsockStreams`, in both directions (a guest request to host address 2 asks the streams for the port; a host stream is offered to a guest port with `open(guestPort:stream:)` and joined when the guest answers). It keeps the peer's credit per connection (`GuestSocket`), holds at most its receive limit of guest bytes for a host stream that is full, takes connections with data in turn one packet each, answers packets that belong to no connection with a reset, and holds the guest's transmit queue once a bounded number of such resets wait to be read. On the KVM host a machine configured with `HostMachineSockets` (`tvmm run --sockets <dir>`) has the device at PCI slot 28, guest address 3 (disks take slots 2 to 27, one fewer than before). The host end is a directory of Unix stream sockets (`TVMMLinux/SocketPorts.swift`): a guest connecting to host port P reaches `<dir>/P` and is refused where nothing listens; a host program reaches guest port P by connecting to `<dir>/guest`, which tvmm listens on, and writing `CONNECT P` and a newline, to which it reads `OK <host port>` and a newline once the guest accepted, the socket being the connection from then on (a refused one is closed with nothing written). The device gives a stopped-state record of its queue positions; connections are not part of it, and a machine restored from a snapshot raises the transport reset event once its processors have their state, so the guest ends the connections it had and makes new ones. Only stream sockets are offered to the guest; the device model's seqpacket transport has no host stream form yet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names the device and not what its host side is on a hosting kernel. A directory is a grant the embedder controls with file permissions, needs no host kernel vsock support or privilege, and the `CONNECT` line is the convention existing host tools for socket devices of this kind already speak. A host stream of the machine that took the snapshot cannot exist in the machine restored from it, and the transport reset event is what virtio defines for exactly that. Raising it before the processors are restored loses the interrupt, which is why it waits for them. A fixed slot keeps the snapshot shape independent of the disk count. Tested by `tvmm/tests/TVMMTests/VsockSwitch.swift` (with the scale benchmark) and, on a Linux guest, `tvmm/tests/TVMMTests/LinuxSockets.swift`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1919, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
