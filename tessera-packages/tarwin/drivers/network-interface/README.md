# Network interface family

The bus-independent `NetworkInterface` family of DeviceKit.md section 11.2.
Ethernet, Wi-Fi, USB network, virtio-net and future network drivers register
the same endpoint shape while frames themselves travel the network ring pair
of Tarwin.md section 21.4, never a control call.

A registered description is validated evidence rather than a bag of fields:
a station hardware address is individual and nonzero, the payload MTU range
stays inside the non-jumbogram 68...65,535 byte contract, queue counts are
positive, offload words carry only wire bits, and multi-queue registration
carries receive-scaling evidence for exactly the same number of queues. The
endpoint also reports link state and speed, counters, receive filtering and
the stack's queue-doorbell signal.

Receive filtering is exact family semantics independent of how perfectly the
hardware implements it. Promiscuous input passes everything; the station
address and broadcast always pass; other individual destinations never do;
nil multicast evidence passes every group address, while an empty list passes
none beyond broadcast. Drivers remain responsible for dropping group frames
that imperfect hardware filtering or a promiscuous hardware mode passed.

The shared wire-frame classifier parses Ethernet II input through nested
802.1Q/provider tags, IPv4 and IPv6, the length-determined IPv6 extension
chain and TCP or UDP. It validates header and transport checksums unless a
completion already proved transport-checksum offload, rejects fragments and
contradictory lengths, preserves Ethernet padding as trailing bytes rather
than packet data, and produces the exact flow tuple consumed by the Toeplitz
receive-scaling model. Both contiguous frames and logical byte streams use
the same rules, so scatter/gather drivers do not copy a frame merely to
classify it. The validated layout also carries TCP/UDP header length and the
checksum field position needed by checksum-completion hardware.

Receive scaling reproduces the programmed hardware shape: a forty-byte
Toeplitz key hashes source and destination addresses and ports in network
byte order, power-of-two queue counts use the low bits directly, and other
counts require a power-of-two indirection table whose entries all name real
queues. Wake patterns are exact masked byte evidence of at most 128 bytes at
a nonnegative frame offset. A pattern with no significant mask bits, wildcard
bits that pretend to carry values, mismatched lengths or an overlong window
is refused before programming; a frame shorter than the whole masked extent
never matches. Logical-byte matching reads only significant bytes, so input
in a ring or buffer chain need not be assembled first.

## Evidence

`tests/NetworkInterfaceTests` covers address validation and formatting,
description admission, offload metadata, exact receive-filter membership,
independent Toeplitz vectors and queue indirection, wake-pattern matching,
IPv4/IPv6/VLAN/extension-header frame classification, checksum and malformed
input refusals, logical-byte scatter/gather parity with the contiguous
parser, and constant-behavior classification of maximum-size frames. These
are wire-format and driver-contract tests, not physical NIC or line-rate
evidence.

Run them with:

```sh
nice -n 10 swift test -j 2 --filter NetworkInterfaceTests
```
