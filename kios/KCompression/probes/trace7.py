import lldb
from collections import Counter

def __lldb_init_module(debugger, internal_dict):
    target = debugger.GetSelectedTarget()
    bp = target.BreakpointCreateByName("lzbitmap_decode")
    debugger.HandleCommand("run")
    process = target.GetProcess()
    thread = process.GetSelectedThread()
    counts = Counter()
    steps = 0
    maxsteps = 30000
    FILE_ENTRY = 0x191771f68
    slide = thread.GetFrameAtIndex(0).GetPC() - FILE_ENTRY
    in_decode = True
    while process.GetState() == lldb.eStateStopped and steps < maxsteps:
        frame = thread.GetFrameAtIndex(0)
        pc = frame.GetPC()
        fn = frame.GetFunctionName() or ""
        if "lzbitmap_decode" in fn and "rle" not in fn:
            counts[pc - slide] += 1
        elif steps > 100 and "lzbitmap" not in fn:
            break
        steps += 1
        thread.StepInstruction(False)
    # compress into basic blocks: consecutive addresses
    lines = []
    lines.append(f"steps={steps} distinct_pcs={len(counts)}")
    # print execution order of first-time visits with hit counts — sort by address
    hot = sorted(counts.items())
    # group contiguous regions
    regions = []
    cur = []
    for addr, c in hot:
        if cur and addr != cur[-1][0] + 4:
            regions.append(cur); cur = []
        cur.append((addr, c))
    if cur: regions.append(cur)
    for reg in regions:
        start, end = reg[0][0], reg[-1][0]
        maxc = max(c for _, c in reg)
        lines.append(f"region {start:x}-{end:x} ({len(reg)} instrs, maxcount={maxc})")
    with open("/tmp/lzbtrace/trace7_out.txt", "w") as f:
        f.write("\n".join(lines) + "\n")
    # also dump per-instruction counts for the row-loop-ish hot region
    detail = "\n".join(f"{a:x}: {c}" for a, c in hot if c > 10)
    with open("/tmp/lzbtrace/trace7_hot.txt", "w") as f:
        f.write(detail + "\n")
    print(f"steps={steps} regions={len(regions)}")
    debugger.HandleCommand("quit")
