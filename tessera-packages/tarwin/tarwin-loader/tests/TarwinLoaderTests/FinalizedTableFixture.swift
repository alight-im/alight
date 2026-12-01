@testable import TarwinLoader

func addFinalizedRegistrationSections(
  file: inout [UInt8], programAt: Int, fileOffset: Int, virtualAddress: Int,
  sectionTableAt: Int, namesAt: Int, alignment: UInt64
) {
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(UInt64(sectionTableAt), 40, 8)
  put(64, 58, 2)
  put(5, 60, 2)
  put(4, 62, 2)

  put(1, programAt, 4)
  put(4, programAt + 4, 4)
  put(UInt64(fileOffset), programAt + 8, 8)
  put(UInt64(virtualAddress), programAt + 16, 8)
  put(0x100, programAt + 32, 8)
  put(0x100, programAt + 40, 8)
  put(alignment, programAt + 48, 8)

  put(0, fileOffset, 4)
  file[fileOffset + 8..<fileOffset + 15] = [1, 0x1a, 1, 0xff, 4, 0, 0]

  var names: [UInt8] = [0]
  func name(_ text: String) -> UInt64 {
    let at = names.count
    names += Array(text.utf8) + [0]
    return UInt64(at)
  }
  let trapName = name(".tirtrap")
  let indexName = name(".eh_frame_hdr")
  let frameName = name(".eh_frame")
  let stringsName = name(".shstrtab")
  file[namesAt..<(namesAt + names.count)] = names[...]
  func section(_ index: Int, _ name: UInt64, _ type: UInt64, _ flags: UInt64,
    _ address: UInt64, _ offset: UInt64, _ size: UInt64)
  {
    let at = sectionTableAt + index * 64
    put(name, at, 4)
    put(type, at + 4, 4)
    put(flags, at + 8, 8)
    put(address, at + 16, 8)
    put(offset, at + 24, 8)
    put(size, at + 32, 8)
  }
  section(1, trapName, 1, 2, UInt64(virtualAddress), UInt64(fileOffset), 4)
  section(2, indexName, 1, 2, UInt64(virtualAddress + 8), UInt64(fileOffset + 8), 7)
  section(3, frameName, 1, 2, UInt64(virtualAddress + 16), UInt64(fileOffset + 16), 4)
  section(4, stringsName, 3, 0, 0, UInt64(namesAt), UInt64(names.count))
}

func testImagePlacement(machine: UInt16, span: Int, alignment: UInt64) -> ImagePlacementReservation? {
  let occupied: [Range<UInt64>] = []
  return occupied.withUnsafeBufferPointer { buffer in
    guard let space = ImagePlacementSpace(
      machine: machine, span: UInt64(span), alignment: alignment, occupied: buffer)
    else { return nil }
    return space.reservation(randomWord: space.positions)
  }
}
