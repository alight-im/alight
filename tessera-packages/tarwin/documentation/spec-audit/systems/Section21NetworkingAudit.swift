import DocKit

/// Specification audit for §21, Networking. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 24823–25972.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§21 Networking — Partial", path: "tarwin/spec-audit/systems/21-networking")
enum Section21NetworkingAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 24823–25972. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "24823-25972")
            .docAttribute("audit-source-sha256", "0f67b4d7d93881384b9ec1b567a822417e83741b26f59a11c1b5c37b0ef8ed3d")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17338 (the change of 17338, NET-114; read, not run), §21.1.
          Passive TCP promotion is now memory-ownership exact. `inputPromoting`
          receives a composition factory for the promoted connection; a nil factory
          commits nothing, so ordinary completion can be retried, while Fast Open
          promotion memory exists before the SYN/ACK is emitted because the peer
          cannot otherwise be prevented from completing a connection the listener
          failed to create. Fast Open cookie authority is owner policy over fixed key
          memory rather than listener-owned storage, and hosted allocation is confined
          to `TcpListenerHosted.swift`. These are transport mechanism and profile
          compile evidence; production TCP/IP acceptance remains open. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "24825-24835")

        DocMarkdown(#"""
        Folded at 16204 (the changes of 16163 and 16196; read, not run), §21.4 and
          §21.6. Virtio-net MMIO multi-queue establishment uses the specified queue
          interleaving and notification shape. `PingTracker` becomes an allocation-free
          owner-storage structure (NET-104): emission-order expiry costs the expired
          prefix rather than every outstanding request, a keyed sequence index avoids
          unrelated scans, re-emission replaces the first tracking after sixteen-bit
          wrap, and a bounded completion ring overwrites the oldest undrained outcome
          only when the owner stops draining. Host mechanism and scale tests only. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "24837-24845")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15930, 15931, 15944, 15949 and 15964; read,
          not run), §21.1. TCP now has passive opens and SYN-cookie behavior in the
          transport core, including exact listener admission behavior under hostile SYN
          pressure. IPv6 source selection follows RFC 6724 ordering, stream connections
          use a fixed slab layout, and scale conformance covers connection/probe
          populations plus paired TCP traffic. These are transport mechanism and scale
          measurements; the conformance machines still lack the reference device and
          external-network evidence required for the section's stronger rows. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "24847-24855")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15795; read, not run), §21 with
          §34.1. `net.packetdrill` is now an on-target guest case on each
          conformance machine: packetdrill-shaped active and passive opens,
          close, reassembly/SACK, input validation, retransmission and timestamp
          scripts run over the kernel's Embedded Swift `TarwinTCP` transport,
          with every outbound segment consumed in exact emission order
          (`conformance/check-network-guest.sh`, `conformance/README.md`). This
          is valuable target protocol evidence, but the machines still have no
          network device and it is not the Linux-comparator or reference-device
          performance evidence section 34 requires. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "24857-24866")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15762, NET-103; read, not run),
          §21.1. IPv6 Redirects are exact-destination host facts rather than
          prefix routes. Wire validation requires RFC 4861 hop-limit, checksum,
          code and address evidence; a target different from the destination
          must be a link-local router, a target equal to the destination means
          the destination is on-link, and acceptance requires the source to be
          the composition-provided current first-hop router. Redirects live in
          a fixed-capacity exact-match cache with keyed lookup and constant-time
          oldest-first eviction under an interface epoch; a target link-layer
          option enters neighbor evidence as STALE rather than reachability
          (`tarwin-net/ipv6/Sources/TarwinNetIPv6/IPv6Redirects.swift`,
          `Neighbors.swift`). Host tests only; no network compositor uses the
          cache in a kernel. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "24868-24880")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15766, under the TCP-001 storage
          contract; read, not run), §21.1. The TCP core's loss recovery now
          carries RFC 8985 RACK-TLP state over one sequence-ordered flight
          record per original contiguous send: partial ACK and SACK overlap
          advance or split accounting conservatively, duplicate-SACK evidence
          distinguishes spurious retransmission, the reordering timer reports
          only newly declared loss, and the RFC 5681 duplicate threshold remains
          only a compatibility fallback. Timer selection is mutually exclusive
          among retransmission timeout, tail-loss probe and zero-window probe;
          TIME-WAIT is armed on entry at two maximum segment lifetimes and a
          retransmitted FIN restarts it (`tarwin-net/tcp/Sources/TarwinTCP/Retransmission.swift`,
          `Connection.swift`). Host tests only; no socket
          task or kernel endpoint composition drives the core. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "24882-24894")

        DocMarkdown(#"""
        Folded at 15710 (the changes of 15626, 15650, 15658 and 15683; read,
          not run), §21.2. `tarwin-net/tcp` lands: a storage-owning,
          caller-driven TCP core — RFC 9293 connection states, sequence
          arithmetic, flow control, retransmission, congestion control and
          accurate-ECN machinery
          (`tarwin-net/tcp/Sources/TarwinTCP/Connection.swift` and its sibling
          files; the TCP-001 decision, whose decisions.md row is among those
          lost on main — this round's header). IPv6 fragmentation is the exact
          RFC 8200 post-7112 division for TCP and UDP profiles, source-only
          (`tarwin-net/ipv6/Sources/TarwinNetIPv6/IPv6Fragmentation.swift`).
          15658 and 15683 are the net package's own kernel-profile conversion
          program and flight-record/byte-ring capacity design in `WORKER.md` —
          a program document, not mechanism; the no-allocation conversion gap
          of the Overall section stands. Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "24897-24910")

        DocMarkdown(#"""
        Folded at 15526 (the change of 15436; read, not run), §21. tarwin-net
          composes transmit metadata and scatter links across the transmit
          bridge (`tarwin-net/Sources/TarwinNet/TxBridge.swift`,
          `NetTxBridge.swift`, `TxPins.swift`, `EthernetLink.swift`), the
          zero-copy stream endpoints carrying pin metadata through the link
          composition. Host tests only; `TarwinNet` remains the module a full
          kernel-profile build fails on (the Overall entry). No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "24912-24918")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15398; read, not run), §21.1 and
          §21.2. ICMPv6 errors now validate checksum, decode the four error
          families exactly, walk bounded quoted extension chains, avoid inventing
          ports on non-first fragments and recover TCP/UDP attribution only when
          the quoted transport prefix exists (`tarwin-net/ipv6/Sources/TarwinNetIPv6/ICMPv6.swift:225`
          to `:313`). This is packet mechanism; it does not resolve the
          second-source-of-truth duplication of the IPv6 package. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "24920-24927")

        DocMarkdown(#"""
        Folded at 15319 (the changes of 15266 and 15267, NET-099; read, not
          run), §21.1 and §21.2. Referenced TCP payload transmission now has the
          exact checksum-completion contract: a reference frame carries the
          folded pseudo/header sum uncomplemented, the pinned source supplies the
          payload sum in place, `completeReferencedChecksum` joins and complements
          it once, and filter/loopback/tunnel paths still materialize bytes rather
          than carrying a reference (`tarwin-net/Sources/TarwinNet/TcpPath.swift:123`
          to `:130`, `:191` to `:216`; `StreamZeroCopy.swift:319` to `:374`).
          The new `tarwin-net/ipv6` package carries strict-memory-safety IPv6
          fixed-header and extension-chain validation, reassembly, neighbor
          discovery, router discovery/SLAAC, routing and dual-stack endpoint
          normalization (`tarwin-net/ipv6/Package.swift:4` to `:15`). **Defect in
          the composition evidence:** most of those files are byte-identical
          copies of files still in `tarwin-net/Sources/TarwinNet` (for example
          `FlowTable.swift`, `Neighbors.swift`, `RouterDiscovery.swift` and
          `IpReassembly.swift`), while nothing outside the new package's tests
          imports `TarwinNetIPv6`; the change therefore adds a second source of
          truth rather than moving the network composition onto one. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "24929-24947")

        DocMarkdown(#"""
        Folded at 15225 (the change of 15158, DV-141; read, not run), §21.4.
          `NetMultiQueue` now makes virtio-net multi-queue activation a validated
          plan: exact receive `2p` / transmit `2p+1` / control `2N` indices,
          refusal of zero, over-maximum, over-ceiling or control-less multi-pair
          plans, and activation only after every chosen receive, transmit and
          control virtqueue is recorded configured
          (`drivers/virtio/Sources/VirtioGuest/NetMultiQueue.swift:16` to `:28`,
          `:65` to `:74`, `:82` to `:153`). This implements the virtio
          configure-before-enable contract in front of
          the existing steering mechanism; it is still host-test mechanism, not
          evidence of multi-queue operation against QEMU or of integration into a
          network interface composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "24950-24961")

        DocMarkdown(#"""
        Folded at 14948 (the change of 14921, NET-097; read, not run): a TCP
          connection tuple is now an inline `TcpTuple` of two `NetAddress` values
          and ports in kernel-profile memory
          (`tarwin-net/Sources/TarwinNet/ConnectionTable.swift`, compiled by
          `check-kernel-profile.sh`); conversion to the demultiplexing index's
          `TcpFlow` happens in place and refuses mixed families. `ConnectionTable`
          remains the hosted owner of connection slots until `TcpConnection` is
          converted, so this is representation mechanism toward §21.1's kernel
          profile, not a new transport behavior. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "24963-24971")

        DocMarkdown(#"""
        Folded at 14905 (the change of 14797, FZ-044; read, not run): the fuzz
          harness gains `endpoint-create`, which invokes the public endpoint-call
          provider once per input through a composition context that records every
          mint, handle pin, user-memory access and completion post. Family,
          protocol, option and entitlement words are raw or boundary-shaped input;
          the oracle fixes the validation order — malformed arguments, then
          entitlement kind, then object-table quota — and verifies that success
          installs exactly the supplied family, protocol, dual-stack and background
          state while every refusal is side-effect free
          (`conformance/fuzz/Sources/NetFuzz/EndpointCreateFuzz.swift`). This is
          negative-input evidence for the endpoint-creation half of §21.2's call
          surface; it exercises no connection, send or receive path. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "24974-24986")

        DocMarkdown(#"""
        Folded at 14905 (the change of 14756, DV-139; read, not run): the
          virtio-net driver negotiates and programs receive-side scaling.
          Configurable RSS queue identifiers are zero-based receive queue numbers
          inside the driver and bits 1 to 16 of the virtqueue index on the wire;
          validation takes the enabled receive-queue count and the negotiated pair
          maximum separately, requires every indirection and unclassified receive
          queue to be enabled, the table length a nonzero power of two within
          `rss_max_indirection_table_length`, the hash bits inside the device's
          supported mask, the key within `rss_max_key_size` and `max_tx_vq` a
          nonzero count within the pair maximum. This is single-device mechanism
          toward the multi-queue scaling §21 does not name but the device's
          reference performance needs; no steerable or measurable multi-queue
          composition answers a connection's distribution yet. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "24987-24999")

        DocMarkdown(#"""
        Folded at 14737 (the changes of 14597 and 14702, NET-095 and NET-096;
          filtered host tests run here, 6 passed), §21.2. Zero-copy UDP checksum
          evidence now treats the payload as the logical concatenation of its
          scatter spans: `ConcatenatedChecksum` carries an odd final byte across
          empty and nonempty span boundaries in wire order and folds only at the
          end (`tarwin-net/Sources/TarwinNet/NetBytes.swift:181` to `:208`), while
          the endpoint fallback feeds those spans without summing each one as an
          independent datagram (`EndpointZeroCopy.swift:21` to `:60`). The tests
          cover odd and empty boundaries, equivalence with one checksum over the
          concatenated bytes, and failure when a span cannot be read
          (`tests/TarwinNetTests/EndpointZeroCopy.swift:312` to `:357`). This
          removes a real mis-checksum of the zero-copy gather path; the hosted
          fallback still copies because it has no direct user-memory checksum
          primitive. NET-096 then makes endpoint shutdown kernel-profile
          mechanism: `EndpointShutdown` validates the endpoint handle and the
          exact read/write rights of the requested half close, while transport
          state is hidden behind `StreamShutdownTarget` rather than a hosted
          concrete class (`Sources/TarwinNet/EndpointShutdown.swift:20` to `:72`).
          `EndpointShutdown` is in `check-kernel-profile.sh:14`; its host tests
          reject malformed how words, wrong handles and missing rights, complete
          pending receive/send operations honestly, propagate FIN and reach
          TIME_WAIT across all three call ISAs
          (`tests/TarwinNetTests/EndpointShutdown.swift:23` to `:128`).
          **Standing gaps:** no linked kernel composes these endpoint providers,
          the worker and interface remain outside the kernel profile, and §21.6's
          target measurements do not exist. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "25002-25027")

        DocMarkdown(#"""
        Folded at 14096 (the change of 14059, DV-135; read, not run), §21.4's
          UDP segmentation offload. The virtio-net guest driver now negotiates
          GUEST_USO4/GUEST_USO6 only behind GUEST_CSUM, uses the virtio
          large-receive posting when any guest TSO or USO feature is negotiated,
          and accepts a UDP_L4 completion only after frame-byte evidence proves
          the negotiated IP family in the fixed IPv4/IPv6 shape Tarwin can
          re-head, with NEEDS_CSUM, a nonzero `gso_size`, no TCP-only ECN bit and
          one buffer. A valid completion becomes Tarwin's UDP-segmentation report;
          `hdr_len` remains untrusted and UFO and mergeable receive buffers remain
          unclaimed. **Gaps:** this is driver mechanism and QTest-style evidence,
          not a composed Tarwin network interface, and the virtio
          `transmit-header-differs-from-layout` defect remains open. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "25029-25041")

        DocMarkdown(#"""
        Folded at 13808 (the change of 13793, NET-090; read, not run), §21.1's
          neighbor/routing mechanism. `EthernetRouteTable`
          (`tarwin-net/Sources/TarwinNet/EthernetRoutes.swift:1` to `:19`) keeps
          on-link prefixes and family gateways in owner-supplied words, stores a
          duplicated prefix once with a reference count, and finds the longest
          covering prefix by exact keyed probes over lengths in use rather than by
          scanning unrelated prefixes. `EthernetLink` formats and uses it for
          on-link declarations and gateways
          (`tarwin-net/Sources/TarwinNet/EthernetLink.swift:146` to `:157`, `:186`
          to `:213`), and `EthernetRoutes.swift` is in the allocation-free kernel
          profile gate. **Gap:** `EthernetLink` itself remains outside that gate
          and still owns array-backed storage, so the production link and any
          composed kernel network interface remain unproven. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "25043-25055")

        DocMarkdown(#"""
        Folded at 13693 (the change of 13668, DV-133; read, not run), §21.4's
          receive-side segmentation/coalescing offload. The virtio-net guest driver
          now negotiates GUEST_TSO4/GUEST_TSO6/GUEST_ECN only behind GUEST_CSUM,
          keeps mergeable buffers, UFO/USO and RSC_EXT unclaimed, requires one
          buffer plus NEEDS_CSUM and a nonzero MSS for a TCP GSO completion, and
          treats `hdr_len` as untrusted. The QTest composition chooses the virtio
          large-receive maximum of 65,550 bytes when either guest TSO feature is
          negotiated; the library itself takes that maximum from its caller, so no
          production driver composition yet proves the posting policy. A valid
          completion is reported to Tarwin's ring as checksum validation, TCP
          segmentation and receive coalescing. **Open
          negative evidence unchanged:** the fuzz ledger still records
          `transmit-header-differs-from-layout`, so transmit checksum offload writes
          the virtio header's checksum fields at wrong offsets. No composed Tarwin
          network interface uses either path. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "25057-25071")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13360, 13434, 13528 and 13531; read, not
          run): NET-085 to NET-089 move five network decisions into owner-formatted
          kernel-profile mechanism — per-connection rendered TCP state, raw/ICMP
          packet views with inline addresses and checked payload bounds, Network
          resource authority separated from the hosted worker, exact UDP ICMP error
          classification, and Ethernet frame views with exact VLAN/tag refusal —
          while DV-132 implements virtio-net TCP segmentation offload. **Standing
          gaps:** the unconverted connection, mailbox and worker objects remain
          hosted, no congestion-control choice or endpoint operation is composed in
          a kernel, and the driver evidence is virtio mechanism rather than a Tarwin
          network interface in use. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "25073-25083")

        DocMarkdown(#"""
        §21.1: SACK, RACK, AccECN, congestion controls, neighbor discovery and
          SLAAC (`tarwin-net/Sources/TarwinNet/NdRuntime.swift:1`), offloads
          (`UdpOffload.swift:5`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "25085-25087")

        DocMarkdown(#"""
        §21.2: registered receive buffers `Receive.swift:36`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "25088-25088")

        DocMarkdown(#"""
        §21.3 rule 1: entitlement checks `NetWorker.swift:445`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "25089-25089")

        DocMarkdown(#"""
        §21.5: departure-time queueing `InterfaceTx.swift:112`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "25090-25090")

        DocMarkdown(#"""
        §21.3 rule 2: per-application interface policy
          `tarwin-net/Sources/TarwinNet/ApplicationPolicy.swift` (NET-027); filters
          run on the packet-filter hook chain (NET-026); endpoint group membership
          drives IGMP/MLD reports through the worker (NET-028).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "25091-25094")

        DocMarkdown(#"""
        §21.2 zero-copy stream send: large stream spans transmit from pinned
          caller memory `tarwin-net/Sources/TarwinNet/StreamZeroCopy.swift` (NET-029).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "25095-25096")

        DocMarkdown(#"""
        Gaps: the hosted composition does not yet supply
          `EndpointCallContext.callerApplication()`, so its endpoints are all
          application 0; §21.6 targets are unmeasured. `TarwinNet` is not in the
          kernel image: only the files named by `tarwin-net/check-kernel-profile.sh`
          compile with `-no-allocations` (NET-036); the rest still allocate.
          At 2534 (NET-037) the gate `tarwin-net/check-kernel-profile.sh:13` holds
          27 of the module's 74 files, with `WordMap` (a fixed open-addressed map
          in owner-supplied words) under the multipath token counts and the accept
          list.
          At 2500 (second tranche) that is 16 of the module's 72 files: the first
          twelve plus `TcpSegment`, `TcpReset`, `TcpReceiveCoalescing` and
          `TcpFastOpen`. The script also refuses array, dictionary, set and class
          types in a converted file. The connection, the worker, the interfaces
          and the endpoints are among the 56 not converted.
          At 2512 (third tranche) the set is 22 of 73 files, adding `IpHeader`,
          `UdpOutput`, `RawOutput`, `Icmp`, `IcmpGeneration` and
          `TcpSegmentation`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "25097-25113")

        DocMarkdown(#"""
        Re-read at 2443. §21.1: BBRv3 `BbrControl.swift`, CUBIC
          `CubicControl.swift`, accurate ECN `AccEcn.swift`, Multipath TCP with
          coupled control `LiaControl.swift`, `MpScheduler.swift`, ARP and neighbor
          discovery behind `EthernetLink.swift` (NET-030). §21.3 rule 3: tunnel
          endpoints `NetWorker.swift:29`. §21.4: receive-side scaling
          `NetInterface.swift:159`, VLAN `EthernetLink.swift:4`, and receive
          coalescing, where a driver's merged TCP run reaches its stream once as one
          segment (`TcpReceiveCoalescing.swift`, NET-035, sequence 2438). §21.5:
          per-flow finish times and departure times `InterfaceTx.swift:48`, `:101`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "25114-25122")

        DocMarkdown(#"""
        `NetInterface.swift:163` (`rssIndirection: [Int]?`) is one of the
          allocating containers that keep `TarwinNet` out of the kernel profile
          (§1.4 rule 1, Overall 1).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "25123-25125")

        DocMarkdown(#"""
        At 2645 (NET-042, landed at 2626), §21.4 ("one ring pair per hardware
          queue, receive-side scaling") with §8.2: input
          staging is `RssLanes` (`tarwin-net/Sources/TarwinNet/RssIngress.swift`),
          in words its owner supplies: frame records in per-queue lists with a
          bitmap for the round-robin turn, bounded, refusing with `.full`.
          `RssIngress.swift` is now in the list `tarwin-net/check-kernel-profile.sh:13`
          compiles as allocation-free Embedded Swift. Still outside that list:
          `NetInterface.swift` (the line above), so an interface with an
          indirection table is not a kernel-profile value, and the array-taking
          `RssIngress` of `LegacyArrayForms.swift` is what the package's other
          sources still call.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "25126-25136")

        DocMarkdown(#"""
        At 2557 (NET-038, landed at 2553) the gate
          `tarwin-net/check-kernel-profile.sh:13` holds 28 of the module's 75
          files: `FlowTable` joins them (connection slots and the keyed tuple index
          in owner-supplied words, under `ConnectionTable.swift`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "25137-25140")

        DocMarkdown(#"""
        Closed at 2693 (NET-044, see the re-read at 2695 below). §21.5
          ("Endpoint traffic carries the QoS of the thread that
          created it"), as read at 2557: the transmit queue acts on a per-packet
          `background` mark (`tarwin-net/Sources/TarwinNet/InterfaceTx.swift:159`)
          and the pump keeps the mark per connection (`NetPump.swift:357`,
          `add(_:background:)`). The one place a stream is added
          (`NetWorker.swift:1571`) leaves it at its default, false, and the
          endpoint calls never pass it for datagrams
          (`EndpointCalls.swift` has no use of it). `EndpointCallContext`
          (`EndpointCalls.swift:10`) has accessors for the caller's entitlements
          and application and none for its thread's class, so the mark has no
          source: no endpoint's traffic is ever `Background`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "25141-25152")

        DocMarkdown(#"""
        At 2594 (NET-040, landed at 2578), §21.1 ("The kernel implements IPv6
          and IPv4"; fragments are not named by the section): reassembly is
          `IpReassembly` (`tarwin-net/Sources/TarwinNet/IpReassembly.swift`), in
          words the owner supplies, with overlap found in bitmaps and a datagram
          with any inexact overlap discarded. It joins the kernel-profile gate:
          `tarwin-net/check-kernel-profile.sh:13` now names 30 of the module's 75
          files. The worker still reaches it through the allocating wrapper
          `IpReassembler` (`LegacyArrayForms.swift:964`, held by
          `NetPump.swift:156`), so the receive path is among the 45 files not
          converted and `TarwinNet` stays out of the kernel image.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "25153-25162")

        DocMarkdown(#"""
        At 2620 (NET-041, landed at 2617), §21.1 ("neighbor discovery and
          ARP"):
          the neighbor cache is `NeighborCache`
          (`tarwin-net/Sources/TarwinNet/Neighbors.swift:293`), in storage its
          owner supplies, found through a keyed table and serviced from a
          deadline heap (`startService`, `serviceNext`, `:546`, `:560`), with no
          scan per packet; `Neighbors` is in the list of files
          `check-kernel-profile.sh` compiles without allocation. The module as
          a whole still does not: the kernel build at 2604 excludes `TarwinNet`
          on `ApplicationPolicy.swift:66`, `DatagramEgress.swift:44` and
          `LegacyArrayForms.swift:333` (Overall 1), so the linked kernel has no
          network stack.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "25163-25174")

        DocMarkdown(#"""
        At 2662 (NET-043), §21.3 rule 3 with §27.3 and §8.2: a packet-filter
          invocation's context is a view of the frame where it lies
          (`tarwin-net/Sources/TarwinNet/PacketFilter.swift:39`,
          `packetFilterFacts` `:90`), and `PacketFilter.swift` is now among the
          files `check-kernel-profile.sh:13` compiles without allocation. The
          worker that opens the view still holds frames as arrays
          (`NetWorker.swift`, `LegacyArrayForms.swift`, both outside that list),
          and no attachment reaches the chain from a system call (§27.4 rule 2,
          see section 27).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "25176-25184")

        DocMarkdown(#"""
        Re-read clause by clause at 2695, with the change of 2693 (NET-044).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "25186-25186")

        DocMarkdown(#"""
        §21.5 ("Endpoint traffic carries the QoS of the thread that created
            it: `Background` traffic yields to other traffic on congested
            links"): `Endpoint.create` asks the composition once
            (`EndpointCallContext.callerIsBackground`,
            `tarwin-net/Sources/TarwinNet/EndpointCalls.swift:22`, used at `:211`)
            and the worker keeps the answer for the endpoint's lifetime
            (`NetWorker.swift:601`, `:616`); datagrams, raw packets, stream
            segments, a listener's replies and the streams it establishes carry
            it (`:1015` to `:1045`, `:2287`, `:2394`, `:2573`). The transmit queue
            finds congestion itself: `InterfaceTxQueue.backlogged`
            (`InterfaceTx.swift:72`) is set when the ring refuses a due packet,
            and while it holds a `Background` packet is chosen only when no other
            packet is due (`:168`). **Gap:** the protocol's default answer is
            false (`EndpointCalls.swift:86`) and the one conformer that overrides
            it is the test double
            (`tarwin-net/tests/TarwinNetTests/EndpointCalls.swift:76`); no
            composition reads a thread's QoS class (§12.1) for it, so outside the
            tests no endpoint is `Background`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "25187-25204")

        DocMarkdown(#"""
        §21.5 ("pacing from departure times set by congestion control,
            which QUIC in user space uses through a per-packet transmit time"):
            closed in the kernel by decision NET-047. A datagram send with flag
            bit 2 gives its transmit time in the first buffer of the message
            (`EndpointCalls.swift` `takeTransmitTime`; `DatagramSend.swift`
            `DatagramSource`), and `NetPump.sendDatagram` and `scheduleDatagram`
            schedule the flow's pacer from it. LibTessera names the bit and the
            value (`SendFlags.transmitTime`, `TransmitTime`,
            `libtessera/Sources/LibTesseraNative/Network.swift`, LT-024); the
            interface document still does not: see open question 16. **Gap:** the
            entry check in front of the network stack still refuses the bit:
            `TarwinKernelCalls.EndpointIoCalls` admits only send flags 0 to 3
            (`tarwin-syscall/providers/Sources/TarwinKernelCalls/EndpointIoCalls.swift:105`,
            `flags & ~3 == 0`), so in a kernel composed with that provider a timed
            send is an invalid argument before `tarwin-net` sees it. LibTessera's
            tests show the words of a timed send behind an entry that admits the
            flag (`libtessera/Tests/LibTesseraNativeTests/Support.swift`
            `SendGate`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "25205-25222")

        DocMarkdown(#"""
        §21.5 ("fair queuing per flow") against the workspace rule that no
            operation scans: each dispatch walks every flow slot of the queue to
            pick the packet with the least finish time
            (`InterfaceTx.swift:149`, `for f in flows`), so one packet's dispatch
            costs the queue's flow capacity, not the number of flows with a due
            packet. Recorded as a cost that grows with configuration; the section
            states no bound.
            Closed at 2713 (NET-045): flows and packets are found by hash chains
            kept in the two slabs, and each flow's head sits in one of three heaps
            (not yet due, due, due `Background`), so a dispatch costs the logarithm
            of the flows with a packet waiting.
            `tests/TarwinNetTests/InterfaceTxScale.swift` checks the order against
            the plain scan and measures the cost at 100,000 waiting flows.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "25223-25235")

        DocMarkdown(#"""
        §21.1: TCP timestamps and window scaling are negotiated in
            `TcpListener.swift:402` and the option forms of
            `LegacyArrayForms.swift:174`; RACK-TLP is `TcpConnection.swift:327`,
            `:332` (RFC 8985); L4S is `PragueControl.swift` with the ECT(1) mark
            of `AccEcn.swift:12`; multicast membership is `GroupMembership.swift`
            (IGMP and MLD, `GroupMembershipTable`, in the kernel-profile list). The option forms and the connection are in files
            outside the kernel-profile list.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "25236-25242")

        DocMarkdown(#"""
        §21.3 rule 1: the bits are `NetWorker.networkClient`, `networkServer`
            (`NetWorker.swift:1321`, `:1322`), `networkRaw` (checked at
            `EndpointCalls.swift:202`) and `networkVpn` (`NetWorker.swift:674`).
            `tessera.network.local` is the literal `1 << 3` at
            `EndpointCalls.swift:204`, not a named constant.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "25243-25247")

        DocMarkdown(#"""
        §21.3 rule 2 ("which interfaces an application may use"): a worker
            serves one interface, so the policy is a set of applications barred
            from it (`ApplicationPolicy.swift:21`, `denied`), installed with a
            `NetworkAuthority` made only from the registered `Network` resource
            (`:9`). The state is Swift sets and dictionaries, one of the three
            files that keep `TarwinNet` out of the kernel image (Overall 1).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "25248-25253")

        DocMarkdown(#"""
        §21.4: `InterfaceKind` has two cases, `hardware` and `loopback`
            (`NetInterface.swift:27`); Ethernet, Wi-Fi, cellular, USB and
            virtio-net are not distinguished by the stack, which matches "the
            kernel sees interfaces". A policy such as the section's own example,
            "no cellular data" (§21.3 rule 2), therefore depends on the network
            service knowing which worker serves a cellular interface; the kernel
            holds no such fact.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "25254-25260")

        DocMarkdown(#"""
        `check-kernel-profile.sh:13` names 33 of the module's 75 files at
            2695.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "25261-25262")

        DocMarkdown(#"""
        §21.6: still unmeasured; the three targets need a kernel that runs
            the stack on the reference devices.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "25263-25264")

        DocMarkdown(#"""
        At 2721, §21.1 (the stack in the kernel) against §34.2: a segment for
          no connection was offered to every registered listener. The listeners
          are now chained per local port (`NetPump.swift:234` to `:242`) and the
          segment walks its destination port's chain only;
          `tests/TarwinNetTests/NetPumpBenchmarks.swift:61` measures one listener
          alone and among 20,000 on other ports. The chains are Swift
          dictionaries, like the listener table before them, so this changes
          nothing in what keeps `TarwinNet` out of the kernel image. Not run for
          this audit.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "25265-25273")

        DocMarkdown(#"""
        At 2839, the change of 2829 (NET-046), §21.1 (MPTCP) against §8.1
          rule 2: the MPTCP option codecs, the token and IDSN derivations and
          the HMACs (`tarwin-net/Sources/TarwinNet/Mptcp.swift`) read and write
          packet views and inline values; the array forms the session code
          still calls are in `LegacyArrayForms.swift`.
          `tarwin-net/check-kernel-profile.sh:13` names 34 of the module's 75
          files; run here at 2839, it compiles them with `-no-allocations` for
          the three targets. The module as a whole still does not (Overall 1):
          the MPTCP session, the connection, the pump and the worker are not
          converted (`tarwin-net/AUDIT.md`, "Kernel profile").
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "25275-25284")

        DocMarkdown(#"""
        Folded at 3028 (NET-048, the change of 2974; read, the script not
          rerun). §8.1 rule 2: the receive ring's queues are indexed in their
          slab (`tarwin-net/Sources/TarwinNet/RxRing.swift`) and the MPTCP
          handshake reads and writes packet views (`MpHandshake.swift`);
          `check-kernel-profile.sh:14` now names 37 files, with `InterfaceTx`,
          `MpHandshake` and `RxRing` added. The module as a whole still does
          not compile with `-no-allocations`: the kernel build's README names
          `TarwinNet` as the one module that needs `TARWIN_KERNEL_PARTIAL=1`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "25285-25292")

        DocMarkdown(#"""
        Folded at 3525 (NET-049, the change of 3087; read, the script not
          rerun). §8.1 rule 2 and §21.4: an interface is an inline value
          (`InterfaceRegistration`, with the name as at most 32 bytes held
          inline) and its addresses a dense list in owner-supplied words, at
          most 64 an interface (`InterfaceAddressList`,
          `tarwin-net/Sources/TarwinNet/NetInterface.swift`);
          `check-kernel-profile.sh:14` names 38 files with `NetInterface`
          added. §21.4 bounds neither an interface's name nor its addresses and
          §32 has no row for them; NET-049 records both bounds as choices. The
          module as a whole still does not compile with `-no-allocations`
          (`tarwin-net/AUDIT.md`, "Kernel profile"), so the entry above stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "25293-25303")

        DocMarkdown(#"""
        Folded at 4111 (NET-050 and NET-051, the change of 3950; read, tests
          not run): `ApplicationPolicyTable`
          (`tarwin-net/Sources/TarwinNet/ApplicationPolicyTable.swift:25`) and
          `RouterDiscoveryTable` (`RouterDiscovery.swift:178`) keep their state
          in the owner's words and are in the list of 40 files
          `tarwin-net/check-kernel-profile.sh` compiles without allocation
          (line 14), of the module's 76. Neither table has a user outside the
          package. **Gaps that stand:** the module as a whole does not compile
          in the kernel profile, so the linked kernel has no network stack
          (Overall 1; the kernel build of 3778 excluded it on 918 diagnostic
          lines, the first in `ApplicationPolicy.swift:66`,
          `DatagramEgress.swift:45` and `LegacyArrayForms.swift:333`, and it was
          not built again here after 3950); and NET-050 and NET-051 are recorded only in
          `tarwin-net/AUDIT.md`, with no row in `docs/decisions.md` (§1.4
          rule 1).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "25304-25318")

        DocMarkdown(#"""
        §21.4 at 4400, found by the fuzzer (FZ-021, the change of 4349; read
          here in the source). `submitFrame` writes a transmit frame's checksum
          start at bytes 8 and 9 of the twelve-byte virtio-net header and the
          checksum offset at bytes 10 and 11
          (`drivers/virtio/Sources/VirtioGuest/Net.swift:137` to `:140`). Virtio
          1.2 section 5.1.6 has `csum_start` at byte 6, `csum_offset` at byte 8
          and `num_buffers` at bytes 10 and 11. A device told `NEEDS_CSUM`
          reads a start of zero and takes the real start as the offset, so a
          frame sent with checksum offload ("the offloads the hardware has
          (checksum", §21.4; the virtio-net of §24.3 is "Multi-queue with
          offloads") leaves with its checksum in
          the wrong bytes or is dropped. Recorded by
          `conformance/fuzz/README.md` ("Open findings",
          `transmit-header-differs-from-layout`) with a replayable seed and
          held as a known issue by
          `conformance/fuzz/tests/VirtioFuzzTests/VirtioFuzzTests.swift:40`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "25320-25335")

        DocMarkdown(#"""
        Folded at 4705 (NET-053, the change of 4635; read, tests not run),
          §21.1 (ARP and neighbor discovery) with §8.2: `NeighborRuntime`
          (`tarwin-net/Sources/TarwinNet/NdRuntime.swift:21`) drives one
          interface's `NeighborCache` and `RouterDiscoveryTable` as a value over
          its owner's storage, each frame written into the owner's buffer and
          handed to `emit` before the call returns; `NdRuntime.swift` joins the
          files `tarwin-net/check-kernel-profile.sh:14` compiles without
          allocation, now 42 of the module's 76. The class `NdRuntime`
          (`LegacyArrayForms.swift:2114`) is the allocating form over it.
          **Gap that stands:** no source outside the package's tests constructs
          either, and the module as a whole is still outside the kernel profile
          (the entry at 4581 above).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "25337-25348")

        DocMarkdown(#"""
        Folded at 4824 (NET-054, the change of 4770; read, tests not run),
          §21.1 ("Multipath TCP"): `MpSendStream` and `MpReceiveStream`
          (`tarwin-net/Sources/TarwinNet/MptcpData.swift:55`, `:576`) hold the
          connection-level send and receive data in a ring and words their
          owner supplies; `MptcpData.swift` joins the files
          `tarwin-net/check-kernel-profile.sh:14` compiles without allocation,
          now 43 of the module's 76. `MpSendPlane` and `MpReceivePlane`
          (`LegacyArrayForms.swift:2257`, `:2361`) are the allocating forms over
          them. **Gap that stands:** the only sources that name either stream
          are those two forms, and the module as a whole is still outside the
          kernel profile.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "25349-25359")

        DocMarkdown(#"""
        Folded at 5046 (NET-055, the change of 4961; read, tests not run),
          §21.1 ("Multipath TCP"): the session scheduler is `MpSendSchedule`
          over one `MpScheduleStorage` of its owner's
          (`tarwin-net/Sources/TarwinNet/MpScheduler.swift:52`, `:32`): the
          send stream of NET-054, the coupled congestion state and two flight
          words a subflow, with a subflow beyond the storage refused. A
          subflow's flight now falls by the payload of the chunk its own TCP
          acknowledged; the scheduler it replaces kept a table from data
          sequence to size that any subflow's acknowledgment emptied (the
          decision's own account of the defect). `MpScheduler.swift` joins the
          files `tarwin-net/check-kernel-profile.sh` compiles without
          allocation, now 44 of the module's 76; `MpScheduler`
          (`LegacyArrayForms.swift:2423`) is the allocating form over it.
          **Gap that stands:** `MpSendSchedule` is named by that form alone, no
          source outside `tarwin-net` names either, and the module as a whole
          is still outside the kernel profile.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "25360-25375")

        DocMarkdown(#"""
        Folded at 5719 (NET-056, the change of 5700; read, tests not run),
          §21.1 ("Multipath TCP"): the session is `MpSessionTable`
          (`tarwin-net/Sources/TarwinNet/MpSession.swift:44`), a value over
          records of five words in storage its owner supplies: subflows, local
          address identifiers, addresses observed and advertised, and withdrawn
          addresses. A subflow the words cannot hold is refused; a withdrawal
          that cannot be remembered makes every address count as withdrawn, so
          a join then needs the exact port of a live subflow or of an
          advertisement; a join nonce is the number of the draw under a keyed
          permutation (`drawNonce`, `:244`), so none is kept. The session it
          replaces kept every nonce and every observed and withdrawn address in
          collections that grew for the life of a connection the peer controls
          (the decision's own account). `MpSession.swift` joins the files
          `tarwin-net/check-kernel-profile.sh` compiles without allocation, now
          45 of the module's 76; `MpSession`
          (`LegacyArrayForms.swift:2602`) is the growing form over it and is
          what `MpPipe` and `NetPump` still hold (`MpPipe.swift:17`,
          `NetPump.swift:1271`). **Gap that stands:** `MpSessionTable` is named
          by that form alone, no source outside `tarwin-net` names either, and
          the module as a whole is still outside the kernel profile.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "25377-25396")

        DocMarkdown(#"""
        Re-read at 5751, clause by clause, caller by caller (last re-read at
          2695; read, no test was run for this
          entry). What composes the stack first, because every clause below
          depends on it: one program constructs a `NetWorker`, the hosted
          kernel (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:113`,
          one worker, interface 1), and its frames are looped back to itself
          ("Until a real driver bridge exists", the comment of
          `serviceNetwork()` there). The linked kernel excludes `TarwinNet`
          (`tessera/build/tarwin-kernel/README.md:90`);
          `tarwin-net/check-kernel-profile.sh:14` still names 45 of the
          module's 76 files. Outside `tarwin-net`, its tests, the fuzz target
          and the `BlockQTest` tool, the module is imported by
          `tarwin-device/restart-paths` and `tarwin-trace/observe` only.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "25397-25409")

        DocMarkdown(#"""
        §21.1 "TCP (RFC 9293 with SACK, timestamps, window scaling,
            RACK-TLP, accurate ECN and L4S; BBRv3 by default, CUBIC
            selectable; Multipath TCP v1)". **Gap, new:** nothing selects a
            control law. `TcpControlLaw` (`TcpConnection.swift:159`) is a
            parameter of the worker's `listen` with the default `.bbr`
            (`NetWorker.swift:1420`); the worker's connect builds its
            connection without one, no endpoint call passes one, and the
            `EndpointOption` list of LibTessera section 15
            (`16-libtessera.md:1556`–`1562`) has no such option. Every
            connection made through the calls is therefore BBRv3, and CUBIC is
            selectable by a test alone. Accurate ECN is negotiated only when
            the law is `.prague` (`TcpConnection.swift:563`, `:602`;
            `TcpListener.swift:540`), so a kernel reached through the calls
            negotiates neither accurate ECN nor L4S. Open question 38.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "25410-25423")

        DocMarkdown(#"""
        §21.1 "UDP with segmentation and receive offload in both
            directions". Receive: a coalesced frame is expanded when the
            driver's completion reports it (`NetWorker.swift:3172`–`3179`).
            Send: the caller cannot ask for segmentation (no call or option
            carries a segment size). **Gap, new:** what the stack does instead
            is segment a datagram the caller never asked to have segmented. A
            datagram larger than the route's MTU is sent, on an interface
            without the offload, as several UDP datagrams of at most the MTU
            each (`NetPump.swift:1721`–`1736`, `udpSegmentedOutput`,
            `LegacyArrayForms.swift:650`), and with the offload as one frame
            the hardware splits the same way (`sendDatagramMerged`,
            `NetPump.swift:1750`). The test
            `testOversizedDatagramSoftwareSplitsWithoutOffload`
            (`tests/TarwinNetTests/NetWorker.swift:1364`) states it: 3,000
            bytes leave as three packets, "each an independently valid wire
            packet", so the peer receives three datagrams where one was sent.
            Nothing on the send side fragments (the only fragment code is
            `IpReassembly`), and no error tells the caller. The section does
            not say what a send larger than the path allows does; "implements
            IPv6 and IPv4" and UDP leave two answers, fragment (IPv4, and IPv6
            at the source) or refuse, and this is neither.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "25424-25444")

        DocMarkdown(#"""
        §21.1 last sentence, "DHCPv4 and DHCPv6 clients, DNS, TLS, QUIC and
            VPN protocols run in user space": holds. No source of `tarwin-net`
            names any of them; the one mention is the comment of
            `NetInterface.swift:43`, addresses "from the network service".
            That no such user-space program exists is a gap of Ember and
            LibTessera, not of this section.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "25445-25450")

        DocMarkdown(#"""
        §21.2 "`Endpoint` objects (LibTessera.md section 15) are the
            kernel's sockets." `EndpointSyncCalls`
            (`EndpointCalls.swift:116`) now answers all fourteen endpoint
            calls and the hosted kernel routes them
            (`TarwindKernel/Calls.swift:557`, `:603`; `CallContext` conforms
            at `EndpointRegistration.swift:9`). **Gaps that stand:** the
            hosted context takes the defaults `callerApplication() -> 0` and
            `callerIsBackground() -> false` (`EndpointCalls.swift:83`, `:86`),
            so every endpoint belongs to application 0 and none is ever
            background (§21.3 rule 2 and §21.5 have nothing to act on).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "25451-25460")

        DocMarkdown(#"""
        §21.2 "Operations are submitted through port rings." **Gap that
            stands.** The ring's backend for "file, network, stream, GPU,
            fence and service-backed calls" is
            `PortRingAsyncCallBackend.submitCall`
            (`tarwin-ipc/Sources/TarwinIPCObservers/RingExecution.swift:76`–`81`);
            nothing in `tarwin-net`, the hosted kernel or the linked kernel
            conforms to it for endpoints. An endpoint operation is a system
            call that later posts a packet to a port handle
            (`EndpointRegistration.swift`, `postCompletion`). The change of
            5905 (IP-076) carries `Channel.write` and `Channel.read` through
            the ring in the linked kernel and no endpoint operation.
            (Narrowed by NET-060: `EndpointRingCalls` in
            `tarwin-net/Sources/TarwinNet/EndpointRing.swift` conforms to it
            for the eight asynchronous endpoint operations, with
            `tests/TarwinNetTests/EndpointRing.swift` driving transfers,
            refusals, cancellation and port close through a real
            `CompletionPort`. What stands: no kernel composition supplies
            `EndpointRingContext`, hands the backend to its ring work or gives
            it the port's parked work of kind 7, and `TarwinNet` is not in the
            kernel profile.)
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "25461-25480")

        DocMarkdown(#"""
        §21.2 "Sends of large buffers pin pages and transmit without
            copying". **Gap that stands, narrower:** the mechanism is there
            (NET-013, NET-029) and runs in tests. In the one composition, the
            context does not implement `pinTransmit`, and the defaults
            `canPinContiguousTransmit` and `canPinTransmit` are false
            (`EndpointZeroCopy.swift:70`, `:76`): every send of the hosted
            kernel copies.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "25481-25487")

        DocMarkdown(#"""
        §21.2 "receives may use buffers registered in advance, which the
            network stack fills directly". **Gap that stands**, in the
            package's own words: "the registration model does not exist as
            such" (`tarwin-net/AUDIT.md:208`–`213`). A receive fills the
            buffers of the operation that was posted; no call registers
            buffers ahead of operations, and LibTessera section 15 defines
            none.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "25488-25494")

        DocMarkdown(#"""
        §21.3 rule 1. The four entitlement bits match
            `tarwin-security/Sources/TarwinSecurity/CodeImage.swift:73`–`81`.
            `NetWorker.networkLocal` exists (`NetWorker.swift:1323`) and
            `create` still writes the literal `(1 << 3)`
            (`EndpointCalls.swift:204`). An endpoint whose process holds only
            the local entitlement may bind 169.254/16, 224/4, fe80::/10 and
            ff00::/8 (`isLocalOnlyTuple`, `NetWorker.swift:1257`–`1265`),
            which is the rule's "link-local and multicast discovery"; it may
            not bind loopback. `16-libtessera.md:1528` says the reverse of the
            same entitlement, "(loopback only)". Open question 37. **Gap that
            stands:** the hosted context maps client, server and local only
            (`EndpointRegistration.swift:16`–`21`), so no process there holds
            raw or VPN.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "25495-25507")

        DocMarkdown(#"""
        §21.3 rule 2 "The network service, holding the `Network` resource,
            installs per-application policy". **Gap that stands.**
            `setApplicationInterfaceAccess` (`ApplicationPolicy.swift:24`) and
            `NetworkAuthority` (`:7`) have no caller outside the package's
            tests, no system call reaches them, and LibTessera section 15
            defines no call for them. "Filters run as packet-filter probes
            (section 27)": filters are attached only by
            `tarwin-trace/observe/Sources/TarwinObserveNet/NetworkFilters.swift:64`,
            `:111` and `:142`, a module that only the conformance registry
            names (`conformance/Sources/HostSuites/Registry.swift:608`). Open
            question 38.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "25508-25518")

        DocMarkdown(#"""
        §21.3 rule 3 "VPN applications with `tessera.network.vpn` receive
            tunnel endpoints". **Gap that stands.** `activateTunnelEndpoint`,
            `configureTunnel`, `clearTunnelRoutes`, `drainTunnel` and
            `injectTunnel` (`NetWorker.swift:660`–`710`) have no caller outside
            the package and its tests; `Endpoint.create` accepts protocols 0
            to 3 (`16-libtessera.md:1533`), none of them a tunnel, and no call
            carries "the traffic the VPN configuration selects". There is no
            "tunnel ring": the two functions that move packets are calls on
            the worker. Open question 38.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "25519-25527")

        DocMarkdown(#"""
        §21.4. No program registers an interface from a driver: no source
            outside `tarwin-net`, its hosted package, its benchmarks and tests
            constructs a `NetRxDriver` or a `NetTxBridge`, and
            `drivers/virtio/Sources/VirtioNetService` imports `TarwinNetWire`
            alone. The finding FZ-021 stands: `VirtioGuest/Net.swift:137`–`140`
            writes the checksum start at bytes 8 and 9 of the transmit header
            (`conformance/fuzz/README.md:77`,
            `transmit-header-differs-from-layout`, still open).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "25528-25535")

        DocMarkdown(#"""
        §21.5. `EndpointIoCalls.swift:105` still refuses send flag bit 2
            (`flags & ~3 == 0`) where `EndpointSyncCalls` accepts it
            (`flags & ~7`), and `EndpointIoContext` has no conformer outside
            tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "25536-25539")

        DocMarkdown(#"""
        §21.6. No target of the table is measured on a reference machine
            (`tarwin-net/AUDIT.md`: "remains unmeasured on reference
            hardware").
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "25540-25542")

        DocMarkdown(#"""
        Folded at 6370 (NET-057, the change of 6213; read, `MessageRing`
          tests run: 10 passed), §21.1 and §21.5. The datagram receive path has
          fixed forms: `MessageRing`
          (`tarwin-net/Sources/TarwinNet/MessageRing.swift:57`),
          `DirectReceiveList` (`:268`), `admitMessage` (`:481`),
          `DatagramGroups` (`Receive.swift:37`), `ReceivePosts` (`:121`) and
          `DatagramBinding` (`:210`). `tarwin-net/check-kernel-profile.sh` now
          names 47 of the module's 77 files (it added `Receive` and
          `MessageRing`), which supersedes the "45 of the module's 76 files"
          of the entry above. **Gap that stands:** `UdpEndpoint`,
          `DatagramPeer` and `MessageQueue` are still the growing forms of
          `LegacyArrayForms.swift` and `UdpMailbox.swift`, 30 files of the
          module are outside the kernel-profile check, and
          `tessera/build/tarwin-kernel/README.md:88`–`:90` still names
          `TarwinNet` as the one module excluded from the linked kernel for
          failing that compile; nothing of this section runs in a kernel.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "25543-25558")

        DocMarkdown(#"""
        Folded at 6511 (NET-058, the change of 6400; read, tests not run),
          §21.1 and §21.5. The datagram send path has fixed forms:
          `DatagramEgressRing`
          (`tarwin-net/Sources/TarwinNet/DatagramEgress.swift:90`; `reserve`
          `:190`, `write` `:223`, `commit` `:240`), `HeldPacket` (`:29`) and
          `DatagramCork` (`:377`). `tarwin-net/check-kernel-profile.sh:14` now
          names 48 of the module's 77 files (it added `DatagramEgress`), which
          supersedes the "47 of the module's 77 files" of the entry above.
          **Gap that stands:** `DatagramSend.swift`, `UdpMailbox.swift` and
          `LegacyArrayForms.swift` are not in that list, and the mailbox
          classes that own and grow the rings' storage are not converted
          (`tarwin-net/AUDIT.md:405`–`:412`); 29 files of the module are
          outside the kernel-profile check, and
          `tessera/build/tarwin-kernel/README.md:88`–`:90` still names
          `TarwinNet` as the one module excluded from the linked kernel;
          nothing of this section runs in a kernel.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "25559-25574")

        DocMarkdown(#"""
        Folded at 7266 (NET-061 and NET-062, the changes of 7073 and 7146;
          read, `TunnelRouteTableTests`, `TunnelRingTests` and
          `TcpOutputRingTests` run here: 19 tests passed), §21.3 rule 3 ("the kernel routes the traffic
          the VPN configuration selects into the application's tunnel ring
          and accepts its decapsulated packets") and §21.1 with §8.1.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "25576-25580")

        DocMarkdown(#"""
        The VPN mechanism has fixed forms in `Tunnel.swift`.
            `TunnelRouteTable`
            (`tarwin-net/Sources/TarwinNet/Tunnel.swift:71`): the selected
            prefixes in words the owner supplies, found through a keyed index
            and a count per prefix length, never by a scan; `replace` (`:254`)
            exchanges one tunnel's set whole or not at all; `tunnel(for:)`
            `:379`, `tunnel(forPacket:)` `:419`. `TunnelRing` (`:626`): the
            selected packets held for the application in a byte ring, with a
            packet and byte budget shared with what the application injected
            (`enqueue` `:744`, `reserveInjection` `:811`, `cancelInjection`
            `:829`). This supersedes one sentence of the §21.3 rule 3 gap
            above, "There is no 'tunnel ring'": the ring's storage form now
            exists.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "25581-25593")

        DocMarkdown(#"""
        A stream's untransmitted payload is `TcpOutputRing`
            (`tarwin-net/Sources/TarwinNet/TcpOutput.swift:30`): owned bytes
            and ranges of pinned sources (§21.2) in storage the owner
            supplies; `append` `:166` and `:183`, `headBytes` `:155`, and
            `adopt` (`:296`), which replaces one source's ranges with owned
            copies in place or leaves the queue as it was.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "25594-25599")

        DocMarkdown(#"""
        `tarwin-net/check-kernel-profile.sh:14` now names 50 of the
            module's 79 files (it added `Tunnel` and `TcpOutput`), which
            supersedes the "48 of the module's 77 files" of the entry above.
            Tests: `tests/TarwinNetTests/TunnelRouteTable.swift` (7),
            `TunnelRing.swift` (7) and `TcpOutputRing.swift` (5), each
            with a model comparison and a cost test at growing sizes.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "25600-25605")

        DocMarkdown(#"""
        **Gaps that stand.** The users of the three forms are unconverted
            and reach them through owners that allocate:
            `NetworkTunnelTable`, `NetworkTunnel` and `TcpOutputQueue`
            (`LegacyArrayForms.swift:3200`, `:3278`, `:3416`), held by the
            worker's dictionary of tunnels (`NetWorker.swift:143`, `:144`)
            and by the connection (`TcpConnection.swift:286`). 29 files of
            the module are outside the kernel-profile check
            (`tarwin-net/AUDIT.md`, "Not converted"), and
            `tessera/build/tarwin-kernel/README.md:90` still names `TarwinNet`
            as the one module excluded from the linked kernel. The rest of
            the §21.3 rule 3 gap is unchanged: `activateTunnelEndpoint`,
            `configureTunnel`, `clearTunnelRoutes`, `drainTunnel` and
            `injectTunnel` (`NetWorker.swift:671` to `:733`) have no caller
            outside the package and its tests, `Endpoint.create` names no
            tunnel protocol, and `TunnelRing` is the worker's queue, mapped
            into no process: an application has no ring to read (open
            question 38). Nothing of this section runs in a kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "25606-25622")

        DocMarkdown(#"""
        Folded at 7724 (NET-063, the change of 7561;
          `TcpFlightRingTests` run here, 4 passed), §21.2 and the kernel
          profile of this section: a stream's transmitted, unacknowledged
          segments are `TcpFlightRing`
          (`tarwin-net/Sources/TarwinNet/TcpFlights.swift:71`), over storage
          the owner supplies: `append` `:308`, `trimFirst` `:387`,
          `index(ofSequence:)` `:477`, `acknowledgeSelectively` `:489`,
          `markLost` `:515`, `firstLost` `:545`, `adopt` `:565`. The cost
          test `testAcknowledgmentCostDoesNotGrowWithFlights` compares 64
          with 32,768 flights.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "25624-25633")

        DocMarkdown(#"""
        `tarwin-net/check-kernel-profile.sh:14` now names 51 of the
            module's 80 files (it added `TcpFlights`), which supersedes "50
            of the module's 79 files" above; 29 files are still outside the
            check.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "25634-25637")

        DocMarkdown(#"""
        **Standing:** the connection does not use the ring.
            `TcpConnection` still holds `flights = TcpFlightQueue()`
            (`TcpConnection.swift:236`), the allocating form
            (`LegacyArrayForms.swift:3535`), so the retransmission queue of a
            running stream is unchanged, and `TarwinNet` is still not in the
            linked kernel. It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "25638-25643")

        DocMarkdown(#"""
        Folded at 7912 (NET-064, the change of 7890; read, tests run), §21.1
          ("The kernel implements ... TCP") under the kernel profile of §8. A
          connection's two ends and the writer of its segments are `TcpPath`
          (`tarwin-net/Sources/TarwinNet/TcpPath.swift`): `writeSegment`
          writes the IP header, the TCP header, the padded options, the
          payload and the checksum at the cursor of a `PacketWriter` over
          storage its caller supplies, and refuses, writing nothing, what
          cannot be sent. It is in the list `check-kernel-profile.sh`
          compiles (`:14`), and `TcpConnection`, `TcpListener`, `NetPump` and
          `TcpService` hold a path instead of two address arrays. The change
          also folds the pseudo-header seed fully, where one fold lost a carry
          (NET-064's own finding).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "79")
            .docAttribute("audit-node-source-lines", "25645-25656")

        DocMarkdown(#"""
        Run here: `TcpPathTests` (12 passed).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "80")
            .docAttribute("audit-node-source-lines", "25657-25657")

        DocMarkdown(#"""
        **Standing:** the array-returning `encode`, `tcpTimestamp` and
            `tcpSynOptions` remain in `LegacyArrayForms.swift` as wrappers
            "until the connection is converted" (NET-064), so a running
            connection still allocates for every segment, and `TarwinNet` is
            still not in the linked kernel. It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "81")
            .docAttribute("audit-node-source-lines", "25658-25662")

        DocMarkdown(#"""
        Folded at 8240 (NET-065, the change of 8156; read, tests run), §21.1
          ("The kernel implements ... TCP", with it MPTCP subflows) under the
          kernel profile of §8 and the performance rule that a segment may not
          cost more as unacknowledged data grows. The mappings a subflow has
          bound and its peer has not acknowledged are `MpMappingRing`
          (`tarwin-net/Sources/TarwinNet/MpMappings.swift:45`): two-word
          records in words the owner supplies (`init(formatting:mappings:)`
          `:66`), in order of subflow sequence number. `append` (`:146`)
          refuses a mapping that starts before the end of the last one, is
          longer than the length limit or does not fit;
          `mapping(startingAt:)` (`:166`) and `continuesMapping(at:)` (`:187`)
          find by bisection; `removeAcknowledged(through:each:)` (`:214`)
          drops from the head. The file is in the list
          `check-kernel-profile.sh` compiles (`:14`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "82")
            .docAttribute("audit-node-source-lines", "25664-25677")

        DocMarkdown(#"""
        Run here: `MpMappingRingTests` (11 passed, among them agreement
            with an array model across sequence wrap and the two cost tests:
            lookup, and binding with acknowledging, do not grow with the
            number of mappings). `check-kernel-profile.sh` was not run.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "83")
            .docAttribute("audit-node-source-lines", "25678-25681")

        DocMarkdown(#"""
        **Standing:** the connection holds the ring through
            `MpMappingQueue` (`TcpConnection.swift:334`), the growing form of
            `LegacyArrayForms.swift:3763`, which allocates its words and
            reallocates to grow (`:3788`), "until the connection is
            converted" (NET-065). A running subflow therefore no longer reads
            or rebuilds the whole table for a segment, and still allocates
            when its mappings outgrow the ring. `TarwinNet` is still not in
            the linked kernel. It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "84")
            .docAttribute("audit-node-source-lines", "25682-25689")

        DocMarkdown(#"""
        Folded at 9032 (NET-066 and NET-067, the change of 8701; read),
          §21 (TCP and MPTCP in the kernel) with §8.1 (no allocation in the
          kernel profile). Two more of the connection's growing arrays have a
          fixed form over words the owner supplies, both compiled by
          `check-kernel-profile.sh`: `MpSubflowEvents`
          (`tarwin-net/Sources/TarwinNet/MpSubflowEvents.swift:123`), six
          rings, one per kind of event a subflow reports to its session, each
          with its own capacity, a full kind refusing the event; and
          `TcpReferenceHolds` (`TcpReferenceHolds.swift:24`), the pinned
          sources a stream still holds, constant to give, acknowledge and
          withdraw.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "85")
            .docAttribute("audit-node-source-lines", "25691-25701")

        DocMarkdown(#"""
        **Gap that stands.** `TcpConnection` still uses the growing forms
            (`TcpReferenceHoldQueue`, `TcpConnection.swift:125`;
            `MpSubflowEventQueue`, `:365`; both in `LegacyArrayForms.swift`),
            so a multipath segment can still allocate and `TarwinNet` is still
            the module the linked kernel's build excludes
            (`tessera/build/tarwin-kernel/README.md`). It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "86")
            .docAttribute("audit-node-source-lines", "25702-25707")

        DocMarkdown(#"""
        Folded at 9247 (NET-068, the change of 9118; read), §21 with §8.1
          (the kernel profile's rule against allocation). A connection now
          puts every segment together through a `PacketWriter`:
          `TcpConnection.writePacket`
          (`tarwin-net/Sources/TarwinNet/TcpConnection.swift:856`) builds the
          options in a `TcpOptionSpace`
          (`tarwin-net/Sources/TarwinNet/TcpOptionSpace.swift:11`), the forty
          bytes of a header's options held inline, with `writeMultipathOption`
          (`:45`) and `placeMultipathOption` (`:67`); the checksum of a
          partial retransmission is summed over the flight ring in place. The
          bytes on the wire are stated to be those of the array form it
          replaces. It implements no rule of §21 that was missing; it removes
          an array per option and a copy per partial retransmission from the
          path.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "87")
            .docAttribute("audit-node-source-lines", "25708-25721")

        DocMarkdown(#"""
        **Gap that stands.** `TcpOptionSpace` is compiled by
            `tarwin-net/check-kernel-profile.sh`; `TcpConnection` is not in
            that script's list, and NET-068 says why: `packet` "remains as the
            one array a segment is written into until the connection takes its
            storage from its owner". The connection is therefore still outside
            the kernel profile, as the entries above record. The status stays
            Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "88")
            .docAttribute("audit-node-source-lines", "25722-25728")

        DocMarkdown(#"""
        Folded at 9418 (NET-069, the change of 9396; read, not run), §21
          with §8.1 (no array in the kernel profile; NET-036). A connection
          sends from views: what it is given is a `PacketBytes`, a segment's
          payload is a `TcpPayload` of one or two pieces where the bytes
          already lie (`tarwin-net/Sources/TarwinNet/TcpPath.swift`), and a
          segment is written into room the connection keeps
          (`TcpSegmentScratch`) or into an inline `TcpHeaderSpace`. The array
          forms remain as an extension in `LegacyArrayForms.swift`, and the
          view forms that share a name are `@_disfavoredOverload`, so every
          existing caller still binds to the array form.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "89")
            .docAttribute("audit-node-source-lines", "25729-25738")

        DocMarkdown(#"""
        **What stands**, by the row's own words: `TcpSegmentScratch` is
            "the growing form in `LegacyArrayForms.swift` until the connection
            takes that room from its owner", and "The answer to a crossed SYN
            is still the listener's array". So the connection's send path is
            not yet free of arrays. No protocol behavior of §21 changes;
            `TcpSendViews` (5 tests) holds the two forms to the same bytes.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "90")
            .docAttribute("audit-node-source-lines", "25739-25744")

        DocMarkdown(#"""
        Folded at 9598 (NET-070, the change of 9583; read,
          `TcpReceiveViewTests` run), §21.1 with §8.1 rule 2. The TCP receive path takes what arrived from views:
          `TcpArrival` (`tarwin-net/Sources/TarwinNet/TcpSegment.swift:230`)
          names a segment's ranges inside the packet and its initializer
          refuses a range that leaves the packet (`:242`), and the connection
          sums a payload that spans mappings through `withReadable`
          (`TcpReceive.swift:281`, `TcpConnection.swift:1139`). The array forms
          stay, marked `@_disfavoredOverload` (17 uses in the module's
          sources). `TcpArrival` is named only inside `tarwin-net`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "91")
            .docAttribute("audit-node-source-lines", "25745-25753")

        DocMarkdown(#"""
        **What stands**, read here and in the row's words:
            `TcpReceiveWindow` (`LegacyArrayForms.swift:941`), "Receive half
            of a stream while its connection still allocates", still owns its
            ring as `[UInt8]` and its run words as `[UInt64]`; and "The Fast
            Open cookie the connection keeps, the peer's crossed SYN
            (`TcpPeerSyn`) and the events drained for the session are still
            copied to arrays". So the receive path is not yet free of arrays.
            No protocol behavior of §21 changes and no status changes.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "92")
            .docAttribute("audit-node-source-lines", "25754-25761")

        DocMarkdown(#"""
        Folded at 10423 (NET-071 and NET-072, the change of 10408; read, not
          run). §21.2's TCP: what a listener keeps of a peer's SYN is one
          inline value (`TcpPeerSyn`, `TcpOptionBytes` of forty bytes,
          `tarwin-net/Sources/TarwinNet/TcpPeerSyn.swift`), its SYN/ACK is
          written through a writer whole or not at all, and half-open
          handshakes are held by `TcpHalfOpenTable` in words the owner supplies
          (`TcpHalfOpens.swift`), both in the kernel profile
          (`check-kernel-profile.sh`). Where the answer's options pass forty
          bytes NET-071 drops the AccECN option first, then the Fast Open
          cookie; the specification and the RFCs name no order, so this is a
          decision, not a deviation. NET-072 changes behavior a peer can see:
          a SYN with a valid Fast Open cookie has its data accepted only when
          the listener can hand the connection on at once, and is otherwise
          answered as an ordinary SYN (RFC 7413 section 4.2 permits it). The
          listener still uses the growing form in `LegacyArrayForms.swift`
          until an owner supplies storage and the key, and no source outside
          `tarwin-net` names either type. No finding; the status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "93")
            .docAttribute("audit-node-source-lines", "25762-25778")

        DocMarkdown(#"""
        Folded at 10557 (NET-073 and NET-074, which landed with the change
          of 10408 and which the entry above did not name; read,
          `TcpJoinResetTableTests` and `TcpListenerViewTests` run here, 11
          passed). §21.2's TCP and MPTCP: a join rejection a
          listener could not send is kept as one inline value and written
          through a writer when the transmit path takes it (`TcpJoinReset`,
          `tarwin-net/Sources/TarwinNet/TcpJoinResets.swift:8`), held by
          `TcpJoinResetTable` (`:58`) in words its owner supplies, in the
          kernel profile (`check-kernel-profile.sh:14`); the listener takes a
          segment as a view of its packet and writes each answer into stack
          space (NET-074), and tells a change of a reserved MPTCP token when
          it happens instead of queueing it for the pump. Nothing here is a
          rule of the specification or changes what a peer sees. As with
          NET-071, the listener reaches the table through the growing form
          (`TcpJoinResets`, `LegacyArrayForms.swift:4313`) until an owner
          supplies storage, and no source outside `tarwin-net` names either
          type. No finding; the status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "94")
            .docAttribute("audit-node-source-lines", "25780-25796")

        DocMarkdown(#"""
        Folded at 10557 (NET-075, the change of 10516; read,
          `MpSubflowEventsTests` run here, 10 passed). §21.2's MPTCP: what a
          subflow reports to its session is taken one event at a time
          (`takeMultipathInbound`, `takeMultipathControl(into:)` and four
          more, `tarwin-net/Sources/TarwinNet/TcpConnection.swift`), and the
          pipe consumes them in its loops (`MpPipe.swift`); the forms that
          return arrays are kept in `LegacyArrayForms.swift` for the tests.
          It removes arrays from a path the kernel profile must compile and
          changes nothing a peer or a caller sees. No finding; the status
          stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "95")
            .docAttribute("audit-node-source-lines", "25797-25806")

        DocMarkdown(#"""
        Folded at 11219 (NET-076, the change of 11176; read, not run),
          §21.1 and §21.2 with §8.1. What a connection says of one segment now
          travels with the segment as a `TcpEmission`
          (`tarwin-net/Sources/TarwinNet/TcpPath.swift:160`; used by
          `TcpConnection.swift` and `MpPipe.swift`, tested by
          `tarwin-net/tests/TarwinNetTests/TcpEmission.swift`): the bytes
          written, the size a segmentation train is cut to, the pinned-source
          reference whose bytes follow as payload, and whether the checksum is
          the partial sum the publisher completes. Fast Open payload the peer
          did not acknowledge stays in the SYN flight and is restated as data
          in place, and `adoptReferences` reads a withdrawn source straight
          into the ring that referred to it. The array forms are wrappers in
          `LegacyArrayForms.swift`. This removes the side-channel class and
          copies from the send path rather than adding a missing rule of §21;
          NET-076 itself says the connection still reaches storage through
          growing wrappers and is not yet compiled without allocation. No
          protocol behavior or status changes.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "96")
            .docAttribute("audit-node-source-lines", "25808-25824")

        DocMarkdown(#"""
        Folded at 11264 (NET-077, the change of 11254; read, not run), the
          same kernel-profile path. A connection now reports a released pinned
          source through a closure its owner supplies with the first referenced
          range, once per source, with whether every byte was acknowledged;
          `TcpReferenceSink` is only the hosted form behind that closure and
          `TcpConnection.swift` names no sink object. No protocol behavior of
          §21 changes; the connection's remaining growing storage is as
          NET-076 records. The status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "97")
            .docAttribute("audit-node-source-lines", "25826-25833")

        DocMarkdown(#"""
        Folded at 11387 (NET-078, the change of 11345, and the `tcp-stream`
          fuzz target of 11376; read, tests not run), §21.2's packet path and §34.1's
          networking suite. `NetRxLanes`
          (`tarwin-net/Sources/TarwinNet/NetRxLanes.swift`) places one
          `InterfaceRxQueue` per hardware receive queue in owner-supplied contiguous
          storage and uses a `WordMap` sized to the total receive slots for the
          bridge-wide live-pin exclusion; posting, completion, delivery and recovery
          use dense queue numbers, and the file is in `check-kernel-profile.sh`'s
          allocation-free compile. `tcp-stream`
          (`conformance/fuzz/Sources/NetFuzz/TcpStreamFuzz.swift`) is an independent
          oracle over hostile reordered, overlapping and conflicting TCP segments,
          FINs, window edges, refusing reads, peeks, acknowledgements and SACK
          blocks, with a named failure vocabulary. **Gaps:** the lanes are still a
          mechanism in `tarwin-net`, not a driver or kernel composition; no NIC
          driver or network stack running in the linked kernel uses them. The fuzz
          target is registered but was not run in this round, so it is harness
          evidence rather than a recorded result. §21's composition and device
          gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "98")
            .docAttribute("audit-node-source-lines", "25835-25852")

        DocMarkdown(#"""
        Folded at 12129 (NET-080, the change of 12070; `TcpReferenceReleaseTableTests`
          run here, 7 passed), §21.2's ownership
          of pinned sender memory. `TcpReferenceReleaseTable`
          (`tarwin-net/Sources/TarwinNet/TcpReferenceReleaseTable.swift:1` to
          `:20`) keeps source-release reports in owner-supplied words with no
          allocation: one inline record per report, an open-addressed source
          index at most half full, backward-shift deletion, and a doubly linked
          reporting-order queue. Withdrawing one source retires only its report,
          draining walks only reports made, a full table refuses unchanged, and
          `move(into:)` carries names and order into larger owner storage
          (`:148` to `:228`). **Gaps:** the hosted sink still grows through array
          storage outside the kernel profile; no NIC driver or linked-kernel
          network stack composes the table. §21's endpoint, interface and
          policy composition gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "99")
            .docAttribute("audit-node-source-lines", "25854-25867")

        DocMarkdown(#"""
        Folded at 12609 (the change of 12592; read, the networking tests not
          run), §21's requirement that connection lookup stay constant with the
          number of unrelated flows. TCP demultiplexing now constructs the inline
          `TcpFlow` directly from a `TcpPath` and passes it through the receive
          fast path instead of first building the array-form tuple
          (`tarwin-net/Sources/TarwinNet/ConnectionTable.swift:29` to `:41`,
          `:76` to `:107`; `NetPump.swift:818`, `:1590`, `:2731`). Lookup remains
          one exact hash lookup; the array form is retained only for hosted
          callers not yet converted. The benchmark target measures the
          inline-flow path near table capacity (`ConnectionTableBenchmarks.swift`
          `checkScale`, `connection inline-flow lookup`), but it was not run
          here. **Gaps:** this is receive-path cost evidence, not a semantic
          networking implementation; endpoint-grant composition, restart
          authority, device evidence and the section's target gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "100")
            .docAttribute("audit-node-source-lines", "25869-25882")

        DocMarkdown(#"""
        Folded at 12654 (the change of 12638; read, tests not run), §21's
          constant-cost receive path. Wire TCP input now forms its inline flow
          key once and reuses that key through the demultiplexer instead of
          reconstructing equivalent keys at successive lookup points
          (`tarwin-net/Sources/TarwinNet/NetPump.swift`, especially the receive
          paths around `:818`, `:1590` and `:2731`). The change is algorithmic
          hygiene on top of the inline-flow table recorded at 12609, not a new
          semantic rule. **Gaps:** no benchmark or network test was run here;
          endpoint composition and target networking evidence stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "101")
            .docAttribute("audit-node-source-lines", "25884-25892")

        DocMarkdown(#"""
        Folded at 13079 (NET-084 and DV-130, the changes of 13076 and 13077;
          read, not run), §21.5's transmit pacing and the network driver's packet
          handling. `FlowPacerTable`
          (`tarwin-net/Sources/TarwinNet/Pacing.swift:92` to `:165`) formats
          owner-supplied words as a keyed table whose two value words are rate and
          next departure. It preserves the pacing law exactly (no credit banking),
          refuses admission of a full table without changing it, inserts an
          admitted key idempotently, uses backward-shift removal and can move all
          state into larger owner storage. `NetPump` now uses the hosted
          `FlowPacerMap` owner for connection, listener and datagram pacing
          (`tarwin-net/Sources/TarwinNet/NetPump.swift:81`, `:134`, `:601`); the
          hosted owner still doubles array storage when full, while a kernel
          composition is expected to size and format the table once. DV-130's
          `netTransportChecksumOffsets`
          (`drivers/virtio/Sources/VirtioGuest/Net.swift:62` to `:144`) streams
          logical frame bytes through stacked VLAN/provider tags and the
          length-determined IPv6 extension-header chain without first copying a
          scatter/gather packet; fragmented packets, ESP, unknown extension types
          and truncated chains return nil rather than guessing the virtio checksum
          placement. **Gaps:** pacing composition inside the linked kernel, NIC
          hardware evidence and end-to-end network conformance remain absent; the
          checksum parser is host/package evidence only. §21 stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "102")
            .docAttribute("audit-node-source-lines", "25894-25915")

        DocMarkdown(#"""
        Folded at 13253 (the change of 13253; read, tests not run), the kernel
          profile and scale shape of §21.1's TCP implementation. `TcpStateTable`
          (`tarwin-net/Sources/TarwinNet/TcpStates.swift:59` to `:116`) keeps the
          pump's last rendered state of each live connection in owner-supplied
          fixed storage keyed through `WordMap`; replacing or reading one snapshot
          is a keyed probe rather than a scan of unrelated connections. The pump
          now uses the exact-capacity hosted wrapper instead of a dictionary
          (`NetPump.swift:89`, `:354` to `:364`, `:450` to `:456`), and
          `TcpStateTableBenchmarkTests` compares 64 with 131,072 held connections.
          `TcpStates.swift` joins the `-no-allocations` kernel-profile compile
          list. **Gaps:** `tarwin-net/AUDIT.md` still says the pump, worker,
          listener, MPTCP pipe, link and endpoint mailboxes are not converted, so
          §21.1 remains far from a kernel-profile TCP stack; and NET-085, cited by
          the implementation and audit, has no central or package decision row at
          13327 (section 38). Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "103")
            .docAttribute("audit-node-source-lines", "25917-25931")

        DocMarkdown(#"""
        Folded at 13262 (DV-131, the change of 13262; read, tests not run),
          §21.4's checksum-offload truthfulness for virtio-net. Before publishing
          virtio `NEEDS_CSUM`, the service now requires fixed-header evidence that
          the frame ends exactly at the IP packet, IPv4 header checksum and length
          evidence verify, UDP length is exact, and the checksum field is the
          folded but uncomplemented pseudo-header seed
          (`drivers/virtio/Sources/VirtioGuest/Net.swift:83` to `:258`; used in
          `VirtioNetService/Service.swift:201` to `:211`). Validation is bounded
          in header size and never scans payload. This prevents an offload bit
          being invented for padded or inconsistent frames, at the cost of falling
          back when evidence is absent. **Gaps:** host tests only; no kernel
          network interface composition or real virtio device run proves the
          transmit path, and the §21.6 performance targets remain unmeasured.
          Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "104")
            .docAttribute("audit-node-source-lines", "25932-25945")

        DocMarkdown(#"""
        Folded at 15123 (FZ-042 and FZ-043, the changes of 14611 and 14672;
          read, targets not run), §21.3's packet-filter boundary. `net-filter`
          treats malformed traffic as a hook hit and checks `PacketFilterContext`
          and `EndpointFilterContext` reads against an independent bounded
          network-order oracle: only widths 1, 2, 4 and 8 wholly inside the
          packet succeed, scalar context lanes are exact and packet memory is
          unchanged (`conformance/fuzz/Sources/NetFuzz/NetFilterFuzz.swift:1` to
          `:217`). `net-filter-chain` drives attach/detach scripts with zero,
          duplicate, cross-direction, missing and boundary-filling tokens against
          an independent token lattice, then drains every live hook and requires
          both directional counts to return to zero
          (`NetFilterChainFuzz.swift:1` to `:200`). Both are registered in the
          fuzz catalogue (`conformance/fuzz/README.md:15` to `:16`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "105")
            .docAttribute("audit-node-source-lines", "25947-25959")

        DocMarkdown(#"""
        Folded at 15123 (the packetdrill Fast Open change of 14754; read, not
          run), §21.1 TCP evidence. The packetdrill model now carries RFC 7413
          cookie requests and cookies separately from raw option bytes: `FO`
          parses as a request, a hexadecimal cookie of the RFC's valid lengths
          becomes a semantic assertion, an invalid length remains only wire
          bytes, and outbound segments must match the script
          (`tarwin-net/tests/TarwinNetTests/Packetdrill.swift:140` to `:206`,
          `:305` to `:309`, `:516` to `:523`). Tests cover a listener answering
          a request with an issued cookie and preservation of an invalid wire
          length (`:580` to `:611`). **Gaps:** these are host harnesses over
          package state machines, not a conformance pass; the network stack is
          still absent from the linked kernel, no live packet filter or TCP Fast
          Open exchange ran on a target, and §21 remains Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "106")
            .docAttribute("audit-node-source-lines", "25960-25972")

    }
}
