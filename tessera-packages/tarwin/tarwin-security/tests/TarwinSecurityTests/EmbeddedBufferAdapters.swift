import TarwinSecurity

// Hosted tests build small inventories as Swift arrays. The kernel API takes
// pinned buffers because boot cannot allocate in the Embedded Swift profile.
func cpuSetSupported(_ architecture: CpuArchitecture, cpus: [CpuFeatures]) -> Bool {
  cpus.withUnsafeBufferPointer { buffer in
    TarwinSecurity.cpuSetSupported(architecture, cpus: buffer)
  }
}

func bootHardeningComplete(_ architecture: CpuArchitecture, cpus: [CpuHardeningState]) -> Bool {
  cpus.withUnsafeBufferPointer { buffer in
    TarwinSecurity.bootHardeningComplete(architecture, cpus: buffer)
  }
}
