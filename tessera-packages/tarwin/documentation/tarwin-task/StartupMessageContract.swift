import DocKit

/// Conceptual documentation for kernel-side Startup message validation: the
/// exact bootstrap wire shape, the identity it proves, and the authority a
/// parent may or may not move into a child.
@DocPage(title: "Startup message contract", path: "tarwin/task/startup-message-contract")
enum StartupMessageContractGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A Tarwin process begins with exactly one handle, its bootstrap channel, and every other piece of startup authority travels in the first and only Startup message on that channel. That arrangement is security-critical rather than a serialization detail. If the kernel lets a process start before the message is proved, user code can consume handles whose identity, tagging, index or provenance was never validated; if the Launcher treats parent-supplied entries as self-describing authority, a child can receive system capabilities merely because its parent asked for their tags. `StartupMessageContract` is therefore the kernel-side launch boundary for the message: it validates the wire in parity with LibTessera's user-side parser and then composes facts only the launch owner can know before the main thread becomes runnable.
        """#)

        DocText("The wire shape is exact").docHeading(1).tocID("the-wire-shape-is-exact")

        DocText(#"""
        The version-one message is a 48-byte little-endian header followed by exactly eight bytes per entry. The header carries the `TSRT` magic, version one, the entry count, three flag bits, the application, process and job identifiers and a zero reserved word. The validator refuses a short header, wrong magic, another version, a count above the channel's 64-handle bound, trailing or missing bytes, a handle-array count different from the entry count, a nonzero reserved word, an out-of-range handle index and reuse of one handle index. Those rules deliberately match the user-side `StartupMessage` parser: every handle received with the message is named by exactly one entry. Kernel validation cannot be weaker than the parser without admitting bytes user code will later reject, and cannot be looser about handle ownership without making the initial handle table ambiguous.
        """#)

        DocText(#"""
        Launch admission adds the facts the parser cannot know. The child-local channel must be the immutable contract's bootstrap channel, because authority arrives only on that exact channel. The number of handles in the message must be the number the validated launch contract records. The main-process flag must match immutable `ProcessIdentity.isMain`; the debug-image flag must agree with developer signing evidence, the certified-device flag with device signing evidence, and the application, process and job fields with the exact process being admitted. Unknown flags are malformed version-one input rather than ignored future authority. Reserved tags, including the synthetic early-system `SystemRoot` tag, may not appear in an ordinary Startup message, and duplicate tags are refused because the runtime's tag lookup cannot represent two different entries as one capability.
        """#)

        DocText("Parent entries move authority, they do not create it").docHeading(1).tocID("parent-entries-move-authority")

        DocText(#"""
        A parent may supply standard input, standard output, standard error and application-defined tags numbered 4096 and above. It may not supply the system channel, Presence, containers, the bundle, entitlements, launch information, the parent channel, the job, the executable, early-system authority or the reserved Tessera range. Those entries are minted or classified by the Launcher because their authority is not the parent's to describe. Every parent entry names a nonzero source handle, and a nonzero rights mask can only narrow rights the source already has. Zero remains the wire's pass-as-is form. Since submission consumes the source handle in the same way as a channel write, repeating one handle in two entries is malformed even when the tags differ: the transfer cannot be an exactly-once move.
        """#)

        DocText(#"""
        Validation happens before any source handle is consumed. This ordering matters as much as the individual checks. A malformed list must not become a partial transfer in which the first few handles disappeared from the parent and the rest never reached the child. The Launcher can therefore use one refusal to leave the launch request unaltered, then either report invalid input or choose not to launch without having to roll back object ownership. Launcher-owned entries are validated by their own minting composition; the parent-entry pass is not a substitute for that composition, only the boundary for authority the parent asked to move.
        """#)

        DocText("Assembly is canonical and provenance-bound").docHeading(1).tocID("assembly-is-canonical-and-provenance-bound")

        DocText(#"""
        The producer uses the same contract as the validator rather than maintaining a second serializer that can drift from it. `StartupMessageContract.assemble` derives the header's application, process, job and flag bits only from immutable launch evidence; they are not fields the Launcher can copy inconsistently. Its input is the complete wire-order entry list plus explicit kernel-side provenance for every entry that carries a parent-supplied StartupEntry. Every validated parent entry must be referenced exactly once, its tag must match the entry that claims it, and Launcher-minted entries use nil provenance. Because message tags are unique, a missing reference is exact evidence that parent authority was dropped rather than a matter of ordering.
        """#)

        DocText(#"""
        Assembly validates the whole shape before writing byte one: entry capacity, output capacity, exact channel handle count, immutable startup authority, parent-entry legality, message tags, handle-index permutation, parent provenance and the parallel channel-transfer evidence. For every parent-backed position that evidence must name the exact moved Launcher-table handle recorded when the launch request was admitted and exactly the rights produced by the entry's pass-as-is or narrowing rule. Every refusal leaves the caller's output unchanged, so a partial message cannot be enqueued accidentally after a failed attempt. On success the emitter writes exactly the canonical 48-byte header and eight-byte entries the parser validates, with handle indexes forming a permutation of the channel handle array. Because provenance and transfer evidence are validated together, the channel owner no longer rediscovers which moved handle and narrowed rights occupy each position from a tag or order hint.
        """#)

        DocText("Absence remains early-system evidence").docHeading(1).tocID("absence-remains-early-system-evidence")

        DocText(#"""
        The validator does not turn a missing Startup message into an ordinary zero-handle launch. LibTessera defines that shape as a process started by the system before any LibTessera process existed. Admission accepts it only when the immutable launch contract already carries every entitlement, system memory-tagging classification, zero startup handles and no phantom handle count. The root Node and Job such a system process receives are runtime/system-service authority outside this message format; they are not smuggled into ordinary launch as tag 15 entries. Conversely, an ordinary Launcher-created process with a message must use the exact message path above even when its entry list is empty.
        """#)

        DocText("Cost and evidence boundary").docHeading(1).tocID("cost-and-evidence-boundary")

        DocText(#"""
        The implementation allocates nothing and reads only the supplied message, assembly and entry buffers. Handle indexes are validated with one 64-bit occupancy word because the channel itself bounds the message to 64 handles. Tag duplicate checks are bounded by the same fixed capacity: the worst case is constant-size launch work, not user-controlled amplification or a scan of unrelated processes. The scale tests repeatedly validate and assemble a maximum-size message and parent-entry list after the tables are fully populated, while the behavioral tests cover exact wire parity, identity and flag mismatches, authority-count mismatch, reserved and duplicate tags, invalid indexes, rights widening, duplicate moved handles, provenance substitution or loss, write-nothing assembly refusal and early-system absence. They do not prove bundle containment, Launcher's minting of container or system channels, channel delivery itself or the runtime's later construction of stdio descriptors; those remain with their owning subsystems and consume this contract as input.
        """#)
    }
}
