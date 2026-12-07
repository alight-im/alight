import DocKit

/// DocKit conversion of `IP-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-097 — One early service's boot sequence (EarlyServiceBoot) is: make the channel pair, install…", path: "tarwin/decisions/ip/ip-097-one-early-service-s-boot-sequence-earlyserviceboot-is-66b80790")
enum DecisionIP097OneEarlyServiceSBootSequence66B80790 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One early service's boot sequence (`EarlyServiceBoot`) is: make the channel pair, install the child end as the process's initial handle, resolve the wiring's entries through the registry, write the startup message through the peer end under the same shape/reserve/preflight/publish ordering as the Launcher's privileged write (IP-004, with trivially-true authority because the kernel mints every handle itself at boot), and register the service only after the write published. Any failure closes the kernel-held peer end and leaves nothing registered, nothing written and nothing consumed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.2 step 1 makes the bootstrap channel the process's initial handle with the startup handles travelling in its one message; registering before the write would let a lookup return a service whose bootstrap channel is not yet carrying its startup message. Sharing the write plan with the Launcher's path keeps one ordering for every privileged startup write instead of two.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2976, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
