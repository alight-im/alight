# Time decisions proposed for the train log

| Id | Decision | Reason |
| --- | --- | --- |
| TS-173 | `deep/check-embedded.sh` holds both the `TarwinTimeDeep` kernel object and the `TarwinTimeDeepCheck` instantiation object to the section 8.1 machine-code rules on every target: no unwind tables, and no floating-point or vector register in the aarch64 object compiled with general registers only and no stack protector. | Deep timekeeping is kernel code under the same section 8.1 rules as the clocks beneath it. The earlier embedded check proved context discipline, unsafe invariants, the recursion bound and no-allocation compilation, but an unwind frame or a vector register introduced by code generation would still have reached a kernel composition undetected. Checking the instantiation object as well as the module object is necessary because generic Embedded Swift operations are fully represented in machine code only after the check target instantiates them. |
