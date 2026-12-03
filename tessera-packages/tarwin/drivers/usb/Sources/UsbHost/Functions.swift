// Functions of more than one interface. A class driver binds to one
// interface node, and some classes spread a function over several: a
// communication function's control interface governs its data interfaces
// (CDC 1.2, section 5.2.3.2, the Union descriptor), and any class may group
// interfaces with an Interface Association Descriptor (USB 3.2, section
// 9.6.4). The driver of the function's first interface has to reach them
// all.

/// The interfaces of the function that `interface` leads, itself included:
/// the range of an association whose first interface it is, and the
/// subordinates its Union descriptor names. Just the interface for a
/// function of one, and for an interface some other one leads. Read from
/// the configuration descriptor as the device sent it; anything malformed
/// adds nothing.
public func usbFunctionInterfaces(configurationBytes bytes: [UInt8], interface: UInt8) -> Set<UInt8> {
  var declared: Set<UInt8> = []
  var offset = 0
  while offset + 2 <= bytes.count {
    let size = Int(bytes[offset])
    guard size >= 2, offset + size <= bytes.count else { break }
    if bytes[offset + 1] == 4, size >= 9 { declared.insert(bytes[offset + 2]) }
    offset += size
  }
  var members: Set<UInt8> = [interface]
  var current: UInt8?
  offset = 0
  while offset + 2 <= bytes.count {
    let size = Int(bytes[offset])
    guard size >= 2, offset + size <= bytes.count else { break }
    switch bytes[offset + 1] {
    case 4 where size >= 9:
      current = bytes[offset + 2]
    case 0x0b where size >= 8:
      // bFirstInterface, bInterfaceCount.
      let first = Int(bytes[offset + 2])
      let count = Int(bytes[offset + 3])
      if first == Int(interface), count >= 1, first + count <= 256 {
        for number in first..<first + count { members.insert(UInt8(number)) }
      }
    case 0x24 where size >= 5 && bytes[offset + 2] == 0x06:
      // bControlInterface, then one subordinate per byte.
      if current == interface, bytes[offset + 3] == interface {
        for index in offset + 4..<offset + size { members.insert(bytes[index]) }
      }
    default: break
    }
    offset += size
  }
  // Only interfaces the configuration has.
  return members.intersection(declared).union([interface])
}
