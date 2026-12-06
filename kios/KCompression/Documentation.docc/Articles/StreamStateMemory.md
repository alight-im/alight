# Stream state memory

The layout and ownership rules of stream state backing stores.

## Overview

Every stream's state memory begins with a 16-byte header:

```
+0   UInt32 operation (0 = encode, 1 = decode)
+4   UInt32 algorithm
+8   UInt32 magic 0xABCD0005
+12  UInt32 size-or-variant word
```

For the LZ4, zlib and LZFSE-family algorithms the word at offset 12 is the effective size of the backing store — the maximum of the required size and the size passed to `compression_stream_init_with_state_buffer`. Required sizes:

| Operation | Algorithm | Required size |
| --- | --- | --- |
| any | 0x100 | 295228 |
| encode | 0x205 | 0 (no fixed requirement) |
| decode | 0x205 | 459080 |
| encode | 0x801 | 2257368 |
| encode | 0x802 | 1637848 |
| encode | 0x891 | 2157368 |
| decode | 0x801, 0x802, 0x891 | 1620288 |

For the LZVN family the word is a variant constant: encode 0x900 → 0x100100, encode 0x901 → 0x90100, decode either → 0x80100.

`compression_stream_get_state_size` reads the stream's state pointer: nil state → 0; size-recording algorithms → the word at offset 12; anything else, LZVN included, → 0. `compression_stream_is_state_valid` takes the state memory pointer itself and returns 1 when the pointer is non-null, the operation word is 0 or 1 and the magic matches — pure memory validation regardless of provenance.

`compression_stream_get_encode_state_size` reports 295228 (0x100), 2257368 / 1637848 / 2157368 (LZFSE variants), 1048832 (0x900), 590080 (0x901), else 0; decode sizes are 295228, 459080, 1620288 and 524544 for the same families.
