import DocKit

/// Shared Ethernet/IP wire-frame classification for network drivers.
@DocPage(title: "Network frame flow classification", path: "tarwin/drivers/network-frame-classification")
enum NetworkFrameClassificationPage {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Network ring records do not classify bytes. They move ownership. A driver that implements receive-side scaling, verifies hardware steering or validates a checksum-offload request still has to answer a precise wire question: where does the IP packet start inside this Ethernet frame, where does its TCP or UDP header start, and what exact source/destination tuple did the hardware hash? `NetworkFrameLayout` is the shared bus-independent answer to that question. USB, Wi-Fi, virtio and future Ethernet drivers consume the same proof rather than carrying four private VLAN and IPv6 extension-header walkers.
        """#)

        DocText("Ethernet is not IP").docHeading(1).tocID("ethernet")

        DocText(#"""
        Driver ring bytes are Ethernet II frames, while the network stack's input pipeline consumes IP packets. That difference is easy to hide in a constant fourteen, and the constant is wrong as soon as an 802.1Q, 802.1ad or provider tag is present. The classifier consumes every tag in wire order until the encapsulated EtherType, records how many it consumed and makes `networkOffset` the first real IP byte. It does not invent a limit of one or two tags: the finite frame itself bounds the loop. Bytes after the IP packet's own length are Ethernet padding, not transport payload, and remain visible as `trailingBytes` instead of being silently classified or rejected.
        """#)

        DocText("A tuple is evidence, not a guess").docHeading(1).tocID("tuple-evidence")

        DocText(#"""
        Only a whole unfragmented TCP or UDP datagram has the transport tuple Tarwin's RSS contract uses. IPv4 must have a valid header shape and header checksum; IPv6 must have a payload extent that fits the frame. Hop-by-hop, routing, destination-options, mobility, HIP, Shim6 and AH headers are walked by their own length rules. A fragment, ESP, an unknown upper protocol or a contradictory extension chain produces exact refusal evidence rather than a tuple extracted from convenient-looking bytes. TCP must prove its data offset and UDP its exact length before either port pair is believed.
        """#)

        DocText(#"""
        Transport checksums are validated by default because a corrupt packet must not steer software input as if it were a proven member of a flow. Hardware checksum-offload evidence can relax exactly that one step through `transportChecksumValidated`; it never relaxes fragmentation, header length, extension-chain or IPv6 zero-checksum structure, and it never covers the separate IPv4 header checksum. The distinction matters: an offload report is evidence about one device responsibility, not permission to trust the whole frame.
        """#)

        DocText("Relationship to the network stack").docHeading(1).tocID("stack-boundary")

        DocText(#"""
        This classifier is not the network stack's admission parser and does not replace it. It deliberately does not implement IPv4 option policy, fragment reassembly, ICMP parameter-problem generation, TCP option semantics, source-address policy or endpoint demux. Its job is narrower and earlier: prove wire placement and flow identity for driver composition. TarwinNet remains authoritative for admission and protocol behavior, just as the network ring remains authoritative for memory ownership. Keeping those boundaries separate prevents a driver-side optimization from becoming a second, subtly different network stack.
        """#)

        DocText("Using the result").docHeading(1).tocID("using-the-result")

        DocText(#"""
        `NetworkReceiveScaling.queue(forFrame:)` composes parsing with the registered Toeplitz key and indirection table. Nil is meaningful evidence: the frame has no provable whole TCP/UDP flow tuple. It must not be coerced to queue zero, because that would concentrate malformed traffic, fragments and every other protocol on one lane and give them a false flow affinity. Composition keeps such input on its hardware-arrival or validation lane. For a successful layout, the returned queue is exactly `queue(for:)` of the parsed flow, so hardware-steering verification and software reproduction cannot diverge in parser details.
        """#)

        DocText("Cost discipline").docHeading(1).tocID("cost")

        DocText(#"""
        Classification is stateless and touches one frame once. VLAN tags advance four bytes at a time, IPv6 extension headers advance by their encoded positive lengths and checksum validation is the single pass the wire format already requires. There is no scan of prior frames, registered interfaces or filter history, so cost does not grow with system scale. The behavioral suite includes maximum non-jumbogram frames to keep that boundary executable rather than implied.
        """#)
    }
}
