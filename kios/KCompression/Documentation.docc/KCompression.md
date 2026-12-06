# ``KCompression``

Portable, byte-exact reimplementation of the Compression framework of the iOS 27 SDK: the buffer API, the stream API, the Swift overlay filters and the container formats.

## Overview

KCompression reproduces the platform byte for byte for every algorithm value the platform encodes or decodes: the same return values and the same output bytes on valid, truncated, corrupted and trailing-data input at any destination size. `compression_algorithm` values include COMPRESSION_LZ4 (0x100), COMPRESSION_LZ4_RAW (0x101), COMPRESSION_ZLIB (0x205), COMPRESSION_LZMA (0x306), COMPRESSION_LZBITMAP (0x702), COMPRESSION_LZFSE (0x801), COMPRESSION_LZVN (0x900), COMPRESSION_BROTLI (0xB02), COMPRESSION_LZRAVEN (0xD05) and COMPRESSION_LZMESH (0xE05), with the wider undocumented value families decoded as the platform decodes them.

The authoritative contract is the package's `SPEC.md`. Parity suites compare both implementations over the full input grid; the reference is iOS 27.

## Topics

### Buffer API

- <doc:BufferAPI>
- <doc:ScratchSizes>

### Stream API

- <doc:StreamAPI>
- <doc:StreamStateMemory>

### Swift overlay

- ``OutputFilter``
- ``InputFilter``
- ``FilterError``
- <doc:OverlayFilters>

### Package interfaces

- ``KCompressionCodec``
- <doc:CodecEntryPoints>
- <doc:AlgorithmFamiliesAndPrivateCodecs>
- <doc:LZVNOpcodeFormat>
