import DocKit

/// DocKit conversion of `PD-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-021 — A session's authority is the node its driver is bound to: the device node gives every…", path: "tarwin/decisions/pd/pd-021-a-session-s-authority-is-the-node-its-a384a42e")
enum DecisionPD021ASessionSAuthorityIsTheA384A42E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A session's authority is the node its driver is bound to: the device node gives every interface and endpoint, an interface node gives that interface's endpoints, class and standard requests addressed to that interface or its endpoints, and read-only standard requests to the device (descriptors, status). No session may send SET_ADDRESS or SET_CONFIGURATION; SET_INTERFACE and CLEAR_FEATURE(ENDPOINT_HALT) are refused as control requests and offered as the set-interface and clear-halt operations. Hubs get no session. Refusals complete as `rejected` with a reason and never reach the device.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.2 publishes one node per device and per interface, and a driver's rights follow its node (Tarwin §19). The four standard requests change state the USB core mirrors (address, configuration, scheduled endpoints, halt state); letting a client send them raw would desynchronize the controller from the device for every other driver on it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2337, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
