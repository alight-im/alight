import TarwinNetIPv6
/// How an ICMP error quoting a UDP endpoint's traffic reaches that endpoint
/// (decision NET-088). Fatal errors reach the endpoint without
/// ReceiveErrorQueue; extended errors require it. Fragmentation-needed is
/// separate because it is an EMSGSIZE/PMTU diagnostic the endpoint completion
/// surface cannot represent.
enum UdpIcmpErrorClass { case fatal, extended, pathMtu }

/// Linux UDP's family-specific fatal/transient classification.
func udpIcmpErrorClass(family: IpFamily, kind: IcmpErrorKind) -> UdpIcmpErrorClass {
  switch kind {
  case .protocolUnreachable, .portUnreachable, .administrativelyProhibited:
    return .fatal
  case .networkUnreachable, .hostUnreachable, .timeExceeded:
    return .extended
  case .fragmentationNeeded:
    return .pathMtu
  case .other(let code):
    if family == .v4 {
      // RFC 1122/Linux: source-route and TOS unreachables are transient;
      // network/host unknown, isolated and precedence failures are fatal.
      switch code {
      case 6, 7, 8, 14, 15: return .fatal
      default: return .extended
      }
    }
    // ICMPv6 destination-unreachable defaults fatal outside the table;
    // only reserved code 2 shares the nonfatal host-unreachable treatment.
    return code == 2 ? .extended : .fatal
  }
}
