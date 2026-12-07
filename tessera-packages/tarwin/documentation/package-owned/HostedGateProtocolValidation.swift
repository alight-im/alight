import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarwin-syscall/hosted/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "Hosted gate protocol, version 1", path: "tarwin/validation/hosted-gate-protocol")
enum HostedGateProtocolValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        [`trap-decode/`](trap-decode/) provides `TarwinTrapDecode`, the dependency-free
        AArch64 decoder shared by the hosted image signer and loader rewriter.
        [`kernel-gate/`](kernel-gate/) contains `TarwinKernelGate` and the
        kernel-backed dispatch and spawned-task tests. Gate transport and image
        rewriting do not depend on the hosted kernel.

        The gate request is a simple Mach message (`GateRequest.messageID`). Its
        destination is the task's gate send right (`COPY_SEND`). It carries a
        `MAKE_SEND_ONCE` reply right in the header. The gate sends and receives with
        one `mach_msg` call. A reply is a simple Mach message (`GateReply.messageID`)
        sent with `MOVE_SEND_ONCE`; it carries no further reply right. The bytes below
        start after the Mach header and exclude the receive trailer.

        | Payload | Little-endian fields in order |
        | --- | --- |
        | Request (88 bytes) | version (u32), reserved zero (u32), Tarwin thread ID (u64), call number (x16, u64), x0 through x7 (u64 each) |
        | Reply (40 bytes) | version (u32), reserved zero (u32), status (x0, u64), detail (x1, u64), first value (x2, u64), second value (x3, u64) |

        The gate receive right identifies the task. The thread ID is an untrusted
        selector within that task; it is not an authority or proof of which instructions
        the task ran. The receiver resolves it against the kernel's thread state and
        uses only the selected thread's registered, bounded shared argument mapping for
        copying arguments beyond the eight inline registers. The pointer in the last
        inline argument for such a call is interpreted under Tarwin §10.2–10.3; it is
        never dereferenced as a host pointer. No out-of-line descriptors are used in
        this version.

        Dispatch uses the train's existing `TarwinABI` register types and syscall
        numbers. Immediate replies consume the send-once right at dispatch; blocking
        calls move ownership of the right into the kernel's wait state, releasing the
        worker to handle another request. Completion consumes the right once;
        cancellation or task teardown releases it if no reply can be sent.

        The wire format does not carry a claimed program counter. A value supplied by
        the caller would not establish trusted call origin.

        `TarwinKernelGate` binds a gate receive port and audited PID to one kernel
        process. A verified trap handler must authorize the captured call registers
        before the matching Mach request can enter `TarwindKernel`. The authorization
        is single-use. The event loop calls `completeReady()` to consume ready kernel
        continuations and reply without making a gate worker wait.

        `HostedSystemCallGate` is the complete hosted composition. `boot` creates a
        kernel with verified rewrite, enrollment and trap-authorization hooks already
        installed; `spawn` creates the kernel exception send right, spawns the
        cooperating task host, registers its audited gate endpoint and transfers task
        lifetime to the kernel in that order. The service's receive workers are a
        pool sized to the host's active cores, as the hosted architecture requires.
        Every worker validates each Mach request it receives through the per-process
        single-use dispatcher and never parks for a blocked Tarwin thread. Ready
        continuations are pumped at the kernel tick while any wait is outstanding
        because the hosted kernel presently has no completion-ready wake edge; an
        idle service sleeps in its port set. A fault that is not a verified gate
        breakpoint falls through to ordinary process termination.
        A process-exit edge withdraws the dead task's registration automatically;
        `removeProcess` or `close` handles launch failure and shutdown ordering. Every
        path withdraws port-set membership, cancels unreplied send-once rights and
        removes verified trap enrollment exactly once.

        A gate answer is owed exactly once for every request the kernel accepted, on
        the send-once right the request carried. A client whose receive fails after
        its request was sent — a timeout, an interruption or a malformed arrival —
        must never use that receive port again: the late answer is indistinguishable
        on the wire from the next call's reply. `GateReplyPort` (`TarwinGateTransport`)
        is the per-thread owner enforcing the rule: it retires such a port, turning
        the late answer into dead-name noise, and allocates lazily on the next call.
        A failure of the send phase owes no answer and keeps the port; the receive
        phase is bit 14 of the `mach_msg` return, the stable mach encoding.

        `GateClient.send` and `GateClient.receive` are the split-phase form of the
        same wire exchange for a client whose run loop cannot block in the combined
        `GateClient.call`: a successful send owes exactly one later reply on the same
        send-once edge, and the independent receive applies the same reply validation
        and timeout ownership rule.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
