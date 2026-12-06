import DocKit

/// The section 34.2 IPC round-trip gate: the workload both systems run, how
/// the Linux comparator measures the same thing, what the value means and
/// why a development host's figures are never gate results.
///
/// Converted from the round-trip sections of
/// `tessera-packages/tarwin/tarwin-ipc/README.md`; the markdown original
/// remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "The Tarwin IPC round-trip gate", path: "tarwin/ipc/round-trip")
enum IPCRoundTrip {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 34.2 gates the IPC round trip against Linux's pipe, Unix-socket and futex ping-pong — budgets `ipc.pipe`, `ipc.unix-socket` and `ipc.futex` of the acceptance catalog. Both sides of the comparison live in `tarwin-ipc` and measure the same thing: a client sends 64 bytes, a server changes every byte of the body and answers with 64, the client checks the answer. Both are pinned to one CPU, a warm-up is not timed, and the value is the timed span divided by the rounds, in microseconds to the picosecond, rounded down. A trial with any failed round has no value.
        """#)

        DocText("The Tarwin side").docHeading(1).tocID("tarwin")

        DocText(#"""
        `TarwinIPCRoundTrip` is the workload a reference device runs, written against three system calls and a clock and nothing else: blocking `Channel.call` on the client's end, `Service.receive` on the server's end and `Service.reply` in its waiting form, which answers one transaction and takes the next request in one system call. The same loops run over LibTessera on a device and over the kernel's service context in the tests, so the workload itself is exercised wherever the kernel is. Tarwin's value is the same for the three budgets: the `Channel.call` round trip of section 16.4 is its answer to all three.

        `RoundTripCapture.write` is the evidence boundary for that measurement. It serializes the canonical version-1 capture into caller-supplied storage with no allocation and no partial write: system and workload tokens, pinned CPU, warm-up count, rounds, interval and failure count are validated and sized before the first byte, and the microsecond value uses exactly the comparator's picosecond-rounded decimal form. A malformed token, a failed trial or insufficient storage yields an empty result rather than evidence that truncates the facts a reviewer needs.
        """#)

        DocText(#"""
        The message both systems exchange is 64 bytes each way, the size section 16.4 rule 4 names. On Tarwin the first 24 are the wire header; the reply carries the same transaction and ordinal with the response flag and every body byte incremented, so a reply cannot be a request handed back undetected. Below the call, the fused reply-and-wait operation publishes the reply, switches to the caller and leaves the server parked as a receiver in one step, so the round trip is two switches whatever the two threads' classes.
        """#)

        DocText("The Linux side").docHeading(1).tocID("linux")

        DocText(#"""
        `linux/ping-pong.c` is the comparator, run by `linux/run.sh` on a Linux machine: ten trials of each workload, each trial's capture written beside the output directory, one line per trial of key, trial, value and unit. A trial without a value stops the run, because a comparator that cannot produce its measurement is missing evidence, never a pass. The comparator measures the same round trip the same way — same message size, same body mutation, same pinning and warm-up rules — so the comparison section 34.2 demands is of two measurements of one thing, not two benchmarks that happen to share a name. Its printed capture has the same version, field order, units and decimal rounding as `RoundTripCapture.write`, which the round-trip tests pin byte for byte.
        """#)

        DocCode(#"""
        sh linux/run.sh <output directory> --cpu 2 --rounds 200000
        """#, language: "sh")

        DocText("Reading the figures").docHeading(1).tocID("reading")

        DocText(#"""
        Figures from a development host are not gate results: section 34.2 measures on the reference devices, all suites and ten trials on the same hardware with the latest stable mainline Linux. What a development figure does prove is the shape of the path — that the fused reply-and-wait keeps the round trip at two switches, that the register-path message never copies through kernel buffers, and that the IPC state machine's share of the budget is small beside the scheduler's, which `DirectSwitchBenchmarkTests` records separately by running the round trip through a CPU that keeps only the ordering facts of the boundary.
        """#)

        DocText(#"""
        `RoundTripWorkloadTests` runs the workload through the kernel's service context, proving the loop, the wire messages and the reply checking against the production state machines. The host benchmark of the direct switch requires cross-module optimization to say anything about the kernel, because the kernel image is Embedded Swift, which always specializes the generic tables, and an unspecialized host build measures the host compiler's framing rather than the mechanism:
        """#)

        DocCode(#"""
        nice -n 10 swift test -c release -j 2 \
          -Xswiftc -enable-testing -Xswiftc -cross-module-optimization \
          --filter 'TarwinIPCTests\.DirectSwitchBenchmarkTests'
        """#, language: "sh")
    }
}
