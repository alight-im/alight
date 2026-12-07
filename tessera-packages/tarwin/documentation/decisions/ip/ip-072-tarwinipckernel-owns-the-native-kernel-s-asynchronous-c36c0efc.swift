import DocKit

/// DocKit conversion of `IP-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-072 — TarwinIPCKernel owns the native kernel's asynchronous signal observers…", path: "tarwin/decisions/ip/ip-072-tarwinipckernel-owns-the-native-kernel-s-asynchronous-c36c0efc")
enum DecisionIP072TarwinipckernelOwnsTheNativeKernelSC36C0EFC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinIPCKernel` owns the native kernel's asynchronous signal observers: `KernelObserverSpace` pools one `SignalObservers` list (eight observers) per observed object in boot storage, found from the object's koid through a chained index with one spin lock per chain, and `KernelObserverContext` conforms to `SignalCaller` so `WaitAsyncCalls` composes over the native call context. A list holds one kernel reference to its object while it has an observer, so an observed object is destroyed only after its observers completed, were cancelled or lost their ports; it holds no handle, so last-handle effects (`PEER_CLOSED`, a port shutting) are unchanged. Everything the machine reports (`signalsChanged`, a port's `rearm` event, `cancelOperation`, `disarmOperation`) only sets fixed flags in the list's record (one change bit, three bits per observer) and queues the record; `settle` delivers outside the reporting locks, in arming order. To route those reports `PortOperation` now carries the `source` object and completion `kind` it was reserved with, and a `SignalObservers` attachment is the slot in its low eight bits and an arming generation above; the space seeds the generation from one counter, so a report about an operation that left its slot never reaches its successor. Lock order: handle table, list, port, wait bucket, index chain, gate. Not yet covered natively: cancelling an observer when the name it was armed through closes. Signal waits carried by a port's submission ring are IP-074 and timer objects IP-073.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §9.6 says observers are kept in the object and woken in arming order but not where their storage lives, how many an object may have, or how delivery avoids the locks the change is reported under (`CallMachine.signalsChanged` may run under an event's lock, the port callbacks under a port's). §9.1 counts kernel references in an object's lifetime; holding one for an operation in flight keeps the header a list evaluates from being recycled without depending on a destruction report, which the call kernel does not make for events, processes or jobs. Flags instead of a queue of reports keep the deferred work bounded under any burst.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1802, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
