import DocKit

/// DocKit conversion of `EX-178` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-178 — Process.launch (TarwinCall.processLaunch, LibTessera 11.2) runs over the native call…", path: "tarwin/decisions/ex/ex-178-process-launch-tarwincall-processlaunch-libtessera-11-2-0fc22ea4")
enum DecisionEX178ProcessLaunchTarwincallProcesslaunchLibtessera110FC22EA4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Process.launch` (`TarwinCall.processLaunch`, LibTessera 11.2) runs over the native call machine in the nested package `tarwin-syscall/launch` (`TarwinLaunchKernel`): `KernelLaunchContext` conforms to `ProcessLaunchContext` over a `LaunchCallMachine`. The spec says the call is served by the Launcher service and gives no transport. The kernel validates the call, moves the request into a record of a boot-sized pool (`KernelLaunchSpace`) and tells the Launcher through `LaunchCallMachine.launchRequested()`; the Launcher takes and answers requests with two private calls authorized by its `Launch` resource, `Launch.next` and `Launch.complete`, in a new bank at `0x10600` of `extensions.txt` so no existing private call is renumbered. The entitlement `tessera.process.launch` is asked of the machine (`permitsLaunch(of:)`); `DENY_LAUNCH` is read from the caller's job and its ancestors.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The request carries capabilities and must survive a Launcher restart being answered with an error, so it is kernel state, not a channel message a restarted service would lose; a channel would also need the kernel to forge a message on the application's behalf. The same resource already authorizes `Process.create` and `Process.start` (EX-146).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 968, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
