import DocKit

/// The bus-independent network-interface family boundary shared by USB,
/// Wi-Fi and future Ethernet or virtual network drivers.
@DocPage(title: "Network interface family", path: "tarwin/drivers/network-interface-family")
enum NetworkInterfaceFamilyPage {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's network stack does not know whether an interface is USB, Wi-Fi, PCIe Ethernet or virtual hardware. It knows the `NetworkInterface` family: fixed hardware address and transmission-unit range, queue count and offload bits, receive-side scaling evidence, link and speed evidence, counters, receive filtering, wake-on-pattern support and the `framesWaiting` wakeup for a queue. Frames themselves never cross that endpoint. They travel through the network ring pair of Tarwin.md section 21.4, whose records carry exact memory ownership rather than packets as values.
        """#)

        DocText("A family, not a USB abstraction").docHeading(1).tocID("bus-independent")

        DocText(#"""
        The family was first implemented beside the USB network class driver because that was the first consumer. Its contract is nevertheless bus-independent, so it now lives in its own `drivers/network-interface` package. That separation matters structurally: a Wi-Fi station can implement the family without depending on USB host rings, xHCI, transfer regions or class descriptors, and the USB driver implements the same contract rather than defining it. Future bus bindings join the same boundary instead of cloning a slightly different endpoint shape.
        """#)

        DocText("Registration evidence is exact").docHeading(1).tocID("registration")

        DocText(#"""
        `NetworkInterfaceDescription` is immutable evidence rather than a mutable bag of registration fields. Its address type carries exactly the six Ethernet octets in network order, so a five- or seven-byte address is not representable. Construction refuses a zero or group station address, an inverted or unreachable transmission-unit range, zero queues, unknown offload bits and multi-queue registrations without the programmed receive-side scaling shape. A driver does not repair such evidence after publication: the function is not a network interface and startup fails closed.
        """#)

        DocText(#"""
        Offloads use the same bit assignments as the network ring record. Those bits are a capability contract in the description and an action or report in one frame. Segmentation and its segment size are one fact, VLAN metadata exists only with the VLAN bit, and a receive-coalescing completion names whether the merged train is TCP or UDP. Unknown bits are never ignored as harmless forward compatibility; they are evidence that the peer does not implement this wire contract.
        """#)

        DocText("Receive-side scaling").docHeading(1).tocID("rss")

        DocText(#"""
        A hardware queue count is not enough to reproduce receive-side scaling. The interface also registers the 320-bit Toeplitz key programmed into the device, and the family implements the hash itself over the validated source/destination address and port tuple in network byte order. Power-of-two queue counts use the hash's low bits directly, matching hardware indirection. Any other count carries the programmed power-of-two indirection table whose entries translate those low bits onto real queues. A registration with several queues but no scaling evidence is refused because software input staging would otherwise invent a different flow affinity than the hardware used. The implementation is parity-tested against both published IPv4 and IPv6 vectors and an independent bit-loop reference written directly from the Toeplitz definition; directionality is part of the algorithm, not corrected or hidden by the family.
        """#)

        DocText("Ownership and completion").docHeading(1).tocID("ownership")

        DocText(#"""
        A transmit completion is memory ownership, not proof of network delivery. Once the driver has copied or otherwise irrevocably accepted the bytes, client memory may be reused even though the frame may later lose a radio contention interval, be dropped by a switch or never be acknowledged. Receive completion is the inverse ownership transfer: the driver copies a frame into a buffer the network stack posted and completes the record with the exact byte count. Any stronger meaning would be a false guarantee no Ethernet-style interface can provide.
        """#)

        DocText("Filtering").docHeading(1).tocID("filtering")

        DocText(#"""
        Receive filtering is exact family semantics rather than a hardware capability bitmap. Unicast to the interface address and broadcast always pass. Nil multicast evidence means every group address; an empty list means none. A driver with imperfect or absent hardware filtering must implement the residual filter itself. Hardware filtering is an optimization only when its behavior is exact enough to preserve that contract. Membership in a programmed group list is hash-table evidence, so admission does not scan the list once per frame even when thousands of groups are registered. The USB network driver therefore programs perfect ECM multicast lists when the function offers them and still reapplies the family filter to every frame it receives, including frames separated from one NCM block. A filter changed while that function is suspended is stored immediately as residual admission evidence but is not put on the bus until resume; power state outranks a hardware-filter optimization.
        """#)

        DocText("Wake on network input").docHeading(1).tocID("wake")

        DocText(#"""
        `wakeOnPattern` means input arriving while the machine sleeps can be used as a registered network wake-pattern source. Hardware may match the pattern itself, but it does not have to: Tarwin's power composition can match the received packet exactly on the kernel input path. The shared `NetworkWakePattern` language is therefore explicit: offsets count from Ethernet destination byte zero, one bits in the mask participate and zero bits are wildcards, payload bits outside the mask are refused as false programmed evidence, a short frame is no match and slot order supplies the exact wake reason. The driver still makes the critical guarantee that the device presents input from the sleep state rather than consuming it invisibly. A USB network adapter whose configuration advertises remote wakeup therefore registers the capability; one without remote wakeup does not. The Wi-Fi data path registers false today because its hardware contract has no suspend/resume or wake-on-wireless primitive at all; setting the bit there would be capability evidence the radio cannot honor.
        """#)
    }
}
