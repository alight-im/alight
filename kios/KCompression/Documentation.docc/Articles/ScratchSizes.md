# Scratch sizes

The per-algorithm constants of `compression_encode_scratch_buffer_size` and `compression_decode_scratch_buffer_size`.

## Overview

Sizes in bytes; 0 means no scratch needed or unsupported. The 27 release's values:

| Algorithm | encode | decode |
| --- | --- | --- |
| 0x100 / 0x101 | 32768 | 0 |
| 0x200-0x209, 0x500-0x509 | 270336 | 131072 |
| 0x306 | 0 | 30080 |
| 0x407 | 0 | 526320 |
| 0x600, 0x601 | 16384 | 0 |
| 0x602 | 65536 | 0 |
| 0x700 | 78811 | 8320 |
| 0x701, 0x702 | 545755 | 8320 |
| 0x801 | 684288 | 47376 |
| 0x802 | 65536 | 47376 |
| 0x891 | 584288 | 22376 |
| 0x8A1 | 684288 | 7944 |
| 0x900 | 524288 | 0 |
| 0x901 | 65536 | 0 |
| 0xA00-0xAFF | 279532 | 0 |
| 0xC00 | 32768 | 0 |
| 0xC10 | 65536 | 0 |
| 0xC20 | 172392 | 5632 |
| 0xD00-0xDFF | 10907568 | 35424 |
| 0xE00 | 323468 | 65536 |
| 0xE01 | 1372044 | 65536 |
| 0xE05 | 1388428 | 65536 |
| 0xE09 | 8728460 | 65536 |

The 26 release reports different sizes for four ranges — DEFLATE decode 131216, LZFSE iBoot decode 8088, LZRAVEN 0 — and agrees everywhere else from 0 to 0x10000.
