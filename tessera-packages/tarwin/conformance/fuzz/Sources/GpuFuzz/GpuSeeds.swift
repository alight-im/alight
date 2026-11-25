/// Starting scripts: each kind of memory admitted, used and withdrawn, and
/// beside it the requests that must be refused.
enum GpuSeeds {
  /// The selector of the address `pages` pages above a base.
  static func at(_ pages: Int) -> UInt8 { UInt8(8 + 2 * pages) }
  /// The selector of a length of `pages` pages.
  static func of(_ pages: Int) -> UInt8 { UInt8(2 * pages) }

  static func system(
    _ allocation: UInt8 = 0, defects: UInt8 = 0, shape: UInt8 = 0, offset: Int = 0,
    pages: Int = 4, at address: UInt8 = at(0), access: UInt8 = 3
  ) -> GpuOperation {
    .mapSystem(
      allocation: allocation, defects: defects, shape: shape, offset: of(offset),
      bytes: of(pages), address: address, access: access)
  }

  static func all() -> [GpuScript] {
    var out: [GpuScript] = []

    // System memory: admitted, resolved, overlapped, unmapped, drained.
    out.append(
      GpuScript(
        shape: 0, draw: 0x12_3456,
        [
          system(), .resolve(address: at(1), fine: 16, bytes: of(1), adjust: 0, access: 1),
          .resolve(address: at(0), fine: 0, bytes: of(4), adjust: 0, access: 2),
          .resolve(address: at(3), fine: 0, bytes: of(1), adjust: 1, access: 1),
          .resolve(address: at(0), fine: 0, bytes: of(1), adjust: 0, access: 4),
          .lookup(address: at(0), bytes: of(4)), .lookup(address: at(0), bytes: of(2)),
          system(1, pages: 16, at: at(4)), system(0, offset: 4, at: at(2)),
          system(0, offset: 4, at: at(20), access: 1),
          .unmap(address: at(0), bytes: of(4), invalidated: 1),
          .unmap(address: at(0), bytes: of(4), invalidated: 0),
          .unmap(address: at(0), bytes: of(4), invalidated: 0), .drain(failAt: 0xff),
          system(),
        ]))
    // Every way a system translation is not what it claims.
    var refused: [GpuOperation] = (0..<8).map { system(defects: 1 << UInt8($0)) }
    refused += [
      system(shape: 1, access: 2), system(shape: 2, access: 1), system(shape: 1, access: 1),
      system(shape: 2, access: 2), system(shape: 4), system(shape: 8), system(shape: 0x10),
      system(shape: 0x14), system(shape: 0x20), system(shape: 0x30), system(shape: 0x40),
      system(shape: 0x80), system(shape: 0xc0), system(2), system(3), system(offset: 30),
      system(offset: 32, pages: 0), system(at: 9), system(at: 0xea), system(at: 0xec),
      system(at: 4), system(at: 0xfb), system(access: 4), system(access: 6), system(access: 0),
      .mapSystem(allocation: 0, defects: 0, shape: 0, offset: 1, bytes: 8, address: at(0), access: 1),
      .mapSystem(allocation: 0, defects: 0, shape: 0, offset: 0xf3, bytes: 0xf3, address: at(0), access: 1),
    ]
    out.append(GpuScript(shape: 0, draw: 1, Array(refused.prefix(20))))
    out.append(GpuScript(shape: 0, draw: 2, Array(refused.dropFirst(20))))

    // Device-local memory: registered, bound, translated, aliased to the CPU
    // and taken apart in the only order that is allowed.
    out.append(
      GpuScript(
        shape: 0, draw: 0x40_0000,
        [
          .register(address: at(16), bytes: of(32), cpuVisible: 1),
          .register(address: at(64), bytes: of(32), cpuVisible: 0),
          .register(address: at(70), bytes: of(16), cpuVisible: 0),
          .register(address: at(0), bytes: of(16), cpuVisible: 1),
          .register(address: 0xe0, bytes: of(16), cpuVisible: 0),
          .register(address: 9, bytes: of(1), cpuVisible: 0),
          .bind(allocation: 3, address: at(16), wrongKind: 1),
          .bind(allocation: 3, address: at(16), wrongKind: 0),
          .bind(allocation: 4, address: at(16), wrongKind: 0),
          .bind(allocation: 4, address: at(64), wrongKind: 0),
          .bind(allocation: 5, address: at(64), wrongKind: 0),
          .bind(allocation: 0, address: at(64), wrongKind: 0),
          .mapDeviceLocal(allocation: 3, flags: 0, offset: 0, bytes: of(8), address: at(0), access: 1),
          .mapDeviceLocal(allocation: 4, flags: 0, offset: of(8), bytes: of(8), address: at(8), access: 4),
          .mapDeviceLocal(allocation: 3, flags: 1, offset: 0, bytes: of(8), address: at(16), access: 1),
          .mapDeviceLocal(allocation: 3, flags: 2, offset: 0, bytes: of(8), address: at(16), access: 1),
          .mapDeviceLocal(allocation: 3, flags: 4, offset: 0, bytes: of(8), address: at(16), access: 1),
          .mapDeviceLocal(allocation: 3, flags: 0, offset: 1, bytes: of(8), address: at(16), access: 1),
          .mapDeviceLocal(allocation: 0, flags: 0, offset: 0, bytes: of(8), address: at(16), access: 1),
          .mapCpu(allocation: 3, flags: 0, access: 3), .mapCpu(allocation: 3, flags: 0, access: 1),
          .mapCpu(allocation: 4, flags: 0, access: 1), .mapCpu(allocation: 3, flags: 128, access: 1),
          .mapCpu(allocation: 3, flags: 16, access: 1), .mapCpu(allocation: 3, flags: 32, access: 1),
          .mapCpu(allocation: 3, flags: 64, access: 1), .mapCpu(allocation: 3, flags: 0, access: 0),
          .unbind(allocation: 3, refuse: 0), .unmapCpu(ticket: 0, unmapped: 1),
          .unmapCpu(ticket: 0, unmapped: 0), .unmapCpu(ticket: 0x80, unmapped: 0),
          .unmapCpu(ticket: 0, unmapped: 0), .unbind(allocation: 3, refuse: 0),
          .unmap(address: at(0), bytes: of(8), invalidated: 0), .unbind(allocation: 3, refuse: 1),
          .releaseCharge(allocation: 3), .unbind(allocation: 3, refuse: 0),
          .unregister(address: at(16), bytes: of(16)), .unregister(address: at(16), bytes: of(32)),
          .releaseCharge(allocation: 3),
        ]))

    out.append(
      GpuScript(
        shape: 0, draw: 0x40_0001,
        [
          .register(address: at(16), bytes: of(32), cpuVisible: 1),
          .bind(allocation: 3, address: at(16), wrongKind: 0),
          .bind(allocation: 4, address: at(16), wrongKind: 0),
          .unregister(address: at(16), bytes: of(32)),
          .mapDeviceLocal(allocation: 5, flags: 0, offset: 0, bytes: of(8), address: at(0), access: 1),
          .mapDeviceLocal(allocation: 3, flags: 0, offset: of(30), bytes: of(8), address: at(0), access: 1),
          .mapDeviceLocal(allocation: 3, flags: 0, offset: 0, bytes: of(8), address: at(0), access: 3),
          .mapDeviceLocal(allocation: 3, flags: 0, offset: of(8), bytes: of(8), address: at(4), access: 3),
          .unbind(allocation: 3, refuse: 0), .releaseCharge(allocation: 3), .drain(failAt: 0),
          .unbind(allocation: 3, refuse: 0), .drain(failAt: 9), .unbind(allocation: 3, refuse: 0),
          .releaseCharge(allocation: 3), .bind(allocation: 3, address: at(16), wrongKind: 0),
        ]))

    // Shared virtual addressing: the address is the process's own.
    func shared(
      _ allocation: UInt8 = 0, flags: UInt8 = 0xc0, at address: UInt8 = at(0),
      mappingOffset: UInt8 = 0, offset: Int = 0, pages: Int = 8, access: UInt8 = 3
    ) -> GpuOperation {
      .mapShared(
        allocation: allocation, flags: flags, address: address, mappingOffset: mappingOffset,
        offset: of(offset), bytes: of(pages), access: access)
    }
    out.append(
      GpuScript(
        shape: 16, draw: 0x7f_ffff,
        [
          shared(), shared(offset: 8), shared(offset: 16), shared(offset: 30), shared(1, at: at(4)),
          shared(1, at: at(40), mappingOffset: of(2)),
          .resolve(address: at(9), fine: 3, bytes: of(2), adjust: 0, access: 2),
          .resolve(address: at(7), fine: 0, bytes: of(2), adjust: 0, access: 1),
          shared(flags: 0xc1, at: at(64)), shared(flags: 0xc2, at: at(64)),
          shared(flags: 0xc4, at: at(64)), shared(flags: 0xc8, at: at(64)),
          shared(flags: 0xd0, at: at(64), mappingOffset: of(1)), shared(flags: 0xe0, at: at(64)),
          shared(flags: 0x40, at: at(64)), shared(flags: 0x40, at: at(64), access: 1),
          shared(flags: 0x80, at: at(64), access: 1), shared(flags: 0, at: at(64)),
          shared(at: 9 + 128), shared(at: 0xfb), shared(at: at(64), mappingOffset: 1),
          shared(at: at(64), pages: 0), shared(2, at: at(64)), shared(3, at: at(64)),
          system(1, at: at(80)), .disconnect, shared(1, at: at(64)),
          .resolve(address: at(1), fine: 0, bytes: of(1), adjust: 0, access: 1),
          .lookup(address: at(0), bytes: of(8)), .drain(failAt: 1), .drain(failAt: 0xff),
        ]))
    out.append(GpuScript(shape: 0, draw: 3, [shared(), .mapDeviceLocal(allocation: 3, flags: 0, offset: 0, bytes: of(8), address: at(0), access: 1)]))

    // The reservation region: filled, wrapped around, refused and reused.
    out.append(
      GpuScript(
        shape: 0, draw: 0,
        [
          .reserve(size: 8, word: 0x80_0000), .reserve(size: 6, word: 0xff_ffff),
          .reserve(size: 6, word: 0xff_ffff), .reserve(size: 7, word: 0xff_ffff), .reserve(size: 8, word: 0),
          .reserve(size: 6, word: 0x10_0000), .release(1), .release(0x80),
          .reserve(size: 0x88, word: 0x80_0000), .reserve(size: 0, word: 5),
          .reserve(size: 1, word: 5), .reserve(size: 2, word: 0xff_ffff), .release(0),
          .reserve(size: 3, word: 0),
        ]))
    out.append(
      GpuScript(
        shape: 0, draw: 0xff_ffff,
        [
          .reserve(size: 9, word: 0), .reserve(size: 10, word: 0), .reserve(size: 11, word: 0),
          .reserve(size: 12, word: 0), .reserve(size: 13, word: 0), .reserve(size: 14, word: 0),
          .reserve(size: 15, word: 0xff_ffff), .reserve(size: 4, word: 0xff_ffff),
          .reserve(size: 5, word: 0x40_0000), .release(2), .reserve(size: 5, word: 0xff_ffff),
        ]))
    out.append(
      GpuScript(
        shape: 0x80, draw: 0x55_5555,
        [.reserve(size: 3, word: 0x55_5555), .reserve(size: 0, word: 1), .release(0), .reserve(size: 0, word: 1)]))

    // A space of another device, a space with room for two, and the larger
    // granules.
    out.append(
      GpuScript(
        shape: 32, draw: 9,
        [
          system(), .register(address: at(16), bytes: of(32), cpuVisible: 1),
          .bind(allocation: 3, address: at(16), wrongKind: 0),
          .mapDeviceLocal(allocation: 3, flags: 0, offset: 0, bytes: of(8), address: at(0), access: 1),
        ]))
    out.append(
      GpuScript(
        shape: 64, draw: 10,
        [
          system(), system(at: at(4)), system(at: at(8)), .releaseCharge(allocation: 0),
          .drain(failAt: 1), .releaseCharge(allocation: 0), .drain(failAt: 0), .drain(failAt: 0xff),
          .releaseCharge(allocation: 0), .releaseCharge(allocation: 0), system(), .releaseCharge(allocation: 2),
        ]))
    for shape: UInt8 in [9, 10, 5, 12, 26] {
      out.append(
        GpuScript(
          shape: shape, draw: 0x30,
          [
            system(pages: 1), system(pages: 1, at: at(1)), system(pages: 1, at: 9),
            .mapShared(allocation: 1, flags: 0xc0, address: at(2), mappingOffset: 0, offset: 0, bytes: of(1), access: 1),
            .register(address: at(1), bytes: of(2), cpuVisible: 1),
            .bind(allocation: 4, address: at(1), wrongKind: 0), .mapCpu(allocation: 4, flags: 0, access: 2),
            .mapDeviceLocal(allocation: 4, flags: 0, offset: 0, bytes: of(1), address: at(3), access: 2),
            .resolve(address: at(1), fine: 255, bytes: 0, adjust: 1, access: 1),
            .reserve(size: 1, word: 0x30), .reserve(size: 12, word: 0),
          ]))
    }
    return out
  }
}
