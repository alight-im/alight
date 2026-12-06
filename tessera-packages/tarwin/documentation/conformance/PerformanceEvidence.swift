import DocKit

/// Conceptual documentation for section 34.2 performance evidence: geometric
/// means are necessary but insufficient unless the measurement method itself
/// is bound, consistent and archived.
@DocPage(title: "Tarwin performance evidence", path: "tarwin/conformance/performance")
enum PerformanceEvidence {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 34.2 compares Tarwin with the latest stable mainline Linux on the same reference hardware, normally as the geometric mean of ten independent runs. The numeric comparison is only valid when both sides execute the required normative workload, or one adapter-selected workload where the specification does not name a tool, at the same version under the same pinned configuration, in isolation, with consistent units and archived raw evidence. A positive number in a result row is therefore not performance evidence by itself.
        """#)

        DocText("Method binding").docHeading(1).tocID("method-binding")

        DocText(#"""
        Every performance capture begins with a strict `tarwin-performance-health` prefix. The prefix binds the collection, reference serial, architecture, logical processor population, measurement-core population, budget key, comparator system, build, trial and execution identity. It also records workload identity and version, a digest of the canonical workload configuration, compiler identity and compiler-options digest, the statistic represented by the row, its unit, sample count, independence, machine isolation and whether the raw evidence is complete. The fields are positional and reordered fields are malformed, so the adapter cannot accidentally interchange method facts. At least one raw byte must follow the terminator; a header-only capture cannot claim complete raw evidence. The checker requires the exact unit from the sealed budget definition before using the number, and requires the machine population to equal the logical CPU count sealed in the reference-ISA feature inventory. That cross-binding gives the per-core UDP rate a machine-checkable denominator and prevents a laboratory from narrowing a machine-width-sensitive measurement by choosing a second processor count. Measurement width is separate because a one-CPU latency experiment or the four-core line-rate measurement need not consume the whole machine; it still has to stay fixed across every system and trial in one comparison, since changing the width changes the experiment. The 100 GbE line-rate budget additionally seals one TCP flow, the 100 billion bit-per-second link rate and the normative maximum measurement-core allowance in its health vocabulary.
        """#)

        DocText(#"""
        Workload, version, configuration and compiler binding must remain identical across every system. Execution identities move in the opposite direction: every system and trial in one budget series must have a distinct identity, making copied or replayed rows machine-visible. The identities are provenance for reviewer inspection rather than proof by themselves that the laboratory truly performed independent runs. Workloads explicitly named by section 34.2 are canonical: fio rows must execute fio, network rows iperf3 or netperf as applicable, SPEC rows SPEC CPU 2017 and the corpus build SwiftPM; substituting a faster lookalike is a method failure. Adapter-selected workloads must still keep one identity across all ten trials of one budget on one reference. The controller does not decide which compiler or configuration is correct; it rejects series whose inputs changed beneath the comparison. SPEC CPU and the build benchmarks are compiler-bound because a different compiler or option set is a different workload, not a performance comparison.
        """#)

        DocText("Sealed method artifacts").docHeading(1).tocID("sealed-method-artifacts")

        DocText(#"""
        The same facts are cross-bound to three physical-reference artifacts. `workload-versions.tsv` is a strict `tarwin-workload-versions` table with exactly one row per budget in controller order, naming the workload and version the laboratory used. `workload-configuration.tsv` is a strict `tarwin-workload-configuration` table whose rows name each budget's configuration digest and carry the reviewable canonical configuration bytes as lowercase hexadecimal UTF-8; the checker recomputes the SHA-256 digest over the decoded bytes. `compiler-options.txt` is a strict `tarwin-compiler-options` table with the same budget population, compiler identity, options digest and hex-encoded reviewable options, also digest-verified. Compiler-bound benchmarks cannot use the `-` toolchain form. The artifacts are sealed into the collection receipt, so a capture whose workload, version, configuration digest, compiler or options digest disagrees with them is a method `FAIL`; a missing or malformed artifact is missing evidence for every dependent performance row.
        """#)

        DocText(#"""
        This binding closes a substitution gap that ten consistent captures cannot close by themselves. An adapter may choose the adapter-selected workload and its exact configuration, because the specification cannot know the laboratory implementation, but it must commit that choice once in reviewable archive evidence. It cannot keep one convenient value in the health rows while archiving unrelated prose under the required artifact names.
        """#)

        DocText("Statistics and comparators").docHeading(1).tocID("statistics-comparators")

        DocText(#"""
        Ordinary benchmark rows carry the `measurement` statistic. Interactive wake latency must be the measured 99th percentile under load and deadline release jitter the measured 99.9th percentile under load; an idle mean cannot satisfy either row. The percentile also has to be measurable from its sample population: p99 rows require at least 100 independent observations per trial and p99.9 rows at least 1,000. Latency uses microseconds except probe overhead, which uses nanoseconds. Throughput uses operations, bytes, packets, transactions or builds per unit time as the sealed definition states. Power rows use watts. Values are positive, finite and unrounded. The machine-readable value is a full positional decimal numeral: it may carry as many fractional digits as fit in the sealed row, but it cannot use scientific notation, a sign, grouping characters, NaN or an infinity. Scoring compares tenth powers of the ten-run geometric mean and threshold with arbitrary-precision decimal integers rather than rounded binary floating point, so a value exactly on a ratio boundary passes and a value below that boundary only in its distant fractional digits still fails. The same exact algebra covers measurements whose magnitude would overflow or underflow a host `Double`; the host representation never decides a train gate.
        """#)

        DocText(#"""
        Comparative baselines are part of the definition: direct Linux, Linux with io_uring, the better of independently measured ext4 and btrfs for each metadata operation, KVM for the guest kernel build and bare-metal Linux for guest CPU-bound work. Absolute interactive and hypervisor targets have no comparator rows. Missing comparator samples make the budget unverified; they cannot be treated as a zero or infinity baseline.
        """#)

        DocText("Failure discipline").docHeading(1).tocID("failure-discipline")

        DocText(#"""
        A missing, malformed, stale, wrong-unit or wrong-build health prefix is `NOT VERIFIED`, as is a missing or malformed method artifact or a measurement value outside the positional-decimal wire vocabulary. Explicit dependence on another run, shared interference, incomplete raw evidence, zero or insufficient samples, the wrong statistic, wrong canonical workload, missing compiler binding, disagreement with the sealed method artifacts, inconsistent series inputs, a machine-population contradiction or a reused execution identity are `FAIL`, because the measurement method contradicts the requirement even when the numbers look favorable. This keeps a laboratory equipment outage distinct from evidence that Tarwin missed a train-blocking gate.
        """#)
    }
}
