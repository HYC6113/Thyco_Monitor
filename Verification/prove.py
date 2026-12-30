"""Check arithmetic and buffer invariants for Thyco Monitor with z3-solver.

Each obligation checks that its input domain is inhabited, then looks for a
counterexample. SAT on the negated property or UNKNOWN fails the run.
"""

import z3 as z


def prove(name, domain, claim):
    solver = z.Solver()
    solver.set(timeout=30_000)
    solver.add(*domain)
    if solver.check() != z.sat:
        raise RuntimeError(f"{name}: unsatisfiable or unknown preconditions")
    solver.add(z.Not(claim))
    result = solver.check()
    if result != z.unsat:
        detail = solver.model() if result == z.sat else solver.reason_unknown()
        raise RuntimeError(f"{name}: {result} {detail}")
    print(f"UNSAT  {name}", flush=True)


def cpu():
    # CPUUsageSampler.sample: subtract at 32 bits, widen before summing.
    old, new = z.BitVecs("old new", 32)
    before, after = z.ZeroExt(32, old), z.ZeroExt(32, new)
    distance = z.If(z.UGE(new, old), after - before, (1 << 32) - before + after)
    prove("CPU modular delta", [], z.ZeroExt(32, new - old) == distance)
    ticks = [z.ZeroExt(32, x) for x in z.BitVecs("user system idle nice", 32)]
    total = sum(ticks)
    prove("CPU idle <= total, exact integer conversion to Double", [],
          z.And(z.ULE(ticks[2], total), z.ULT(total, 1 << 34),
                (total == 0) == z.And([x == 0 for x in ticks])))


def memory():
    # MemoryMonitor.usage: check every intermediate in mathematical integers
    # before relying on Swift's checked unsigned arithmetic.
    pages = z.Ints("wired compressed purgeable file free speculative internal")
    physical = z.Int("physical")
    domain = [z.And(p >= 0, p < 2**32) for p in pages]
    domain += [physical >= 0, physical < 2**64]
    for size in (4096, 16384, 65536):
        byte_counts = [p * size for p in pages]
        wired, compressed, purgeable, file, free, speculative, internal = byte_counts
        app = z.If(internal > purgeable, internal - purgeable, 0)
        available = z.If(free > speculative, free - speculative, 0)
        cached = file + purgeable
        fallback = app + wired + compressed
        used = z.If(physical > available + cached, physical - available - cached, fallback)
        values = byte_counts + [app, available, cached, available + cached, fallback, used]
        prove(f"memory UInt64 bounds and saturation, page size {size}", domain,
              z.And(*[z.And(v >= 0, v < 2**64) for v in values],
                    app <= internal, available <= free,
                    z.Implies(physical > available + cached, used + cached + available == physical)))


def network_parser():
    # NetworkInterfaceReader.decode: loop induction on count - offset.
    count, offset, length, stride, info, address = z.Ints("count offset length stride info address")
    loop = [0 <= offset, offset < count, count < 2**63]
    header = loop + [count - offset >= 4]
    prove("route length and type reads", header, z.And(offset + 2 <= count, offset + 3 < count))
    message = header + [length >= 4, length < 2**16, length <= count - offset]
    end = offset + length
    prove("route cursor stays in bounds and strictly advances", message,
          z.And(end <= count, count - end < count - offset))
    interface = message + [0 < info, info <= stride, 0 < address, length >= stride + address]
    prove("IFINFO2 and sockaddr_dl loads stay in the same message", interface,
          z.And(offset + info <= end, offset + stride + address <= end))


def stereo():
    # StereoLevels.init: after clamping and conversion, the normalized pan is
    # in [-1,1]. Stage 1 uses the exact Float32 add/subtract operations.
    f = z.Float32()
    pan = z.FP("pan", f)
    zero, one = z.FPVal(0, f), z.FPVal(1, f)
    left = z.fpSub(z.RNE(), one, z.If(pan > zero, pan, zero))
    right = z.fpAdd(z.RNE(), one, z.If(pan < zero, pan, zero))
    prove("stereo Float32 gains stay bounded, one channel has unity gain",
          [-one <= pan, pan <= one],
          z.And(zero <= left, left <= one, zero <= right, right <= one,
                z.Or(z.fpEQ(left, one), z.fpEQ(right, one))))

    # Stage 2 only needs the nearest-rounding contract. Since zero and peak
    # are both representable, the rounded product is at least as close as
    # either candidate. This also covers rounding to a subnormal or to zero.
    peak, gain, rounded = z.Reals("peak gain rounded")
    exact = peak * gain
    error = z.Abs(rounded - exact)
    prove("stereo rounded product preserves peak under nearest rounding",
          [0 <= peak, peak <= 1, 0 <= gain, gain <= 1,
           error <= z.Abs(exact), error <= z.Abs(peak - exact)],
          z.And(0 <= rounded, rounded <= peak, z.Implies(gain == 1, rounded == peak)))


def audio_buffers():
    # AudioCatalog.channelCount: arm64 AudioBufferList has an 8-byte header
    # and 16-byte buffers. The size returned by CoreAudio is a UInt32.
    size, count, index = z.Ints("received buffers index")
    valid = [8 <= size, size < 2**32, 0 <= count, count <= (size - 8) / 16]
    prove("hot-plug buffer load fits the returned length", valid + [0 <= index, index < count],
          8 + index * 16 + 16 <= size)

    # Induction on the number of UInt32 channel counts already consumed.
    channels, total = z.Ints("channels total")
    step = valid + [0 <= index, index < count, 0 <= channels, channels < 2**32,
                    0 <= total, total <= index * (2**32 - 1)]
    prove("audio channel accumulation fits Int64", step,
          z.And(total + channels <= (index + 1) * (2**32 - 1), total + channels < 2**63))


def battery():
    # BatteryMonitor.watts rejects an overflowing product. For all remaining
    # positive products the two integer divisions round to the nearest watt.
    product = z.Int("milliamp_millivolt_product")
    milliwatts = product / 1000
    watts = (milliwatts + 500) / 1000
    prove("telemetry intermediate fits Int64 and rounds half up", [0 < product, product < 2**63],
          z.And(milliwatts + 500 < 2**63, watts == (product + 500_000) / 1_000_000))


def generation():
    # The main panel and scheduler compare a captured UInt with today's
    # generation. Require fewer than 2^64 invalidations per outstanding callback.
    token, changes = z.BitVecs("token changes", 64)
    prove("invalidated callback cannot match after UInt64 wrap", [changes != 0],
          token + changes != token)


if __name__ == "__main__":
    cpu()
    memory()
    network_parser()
    generation()
    audio_buffers()
    battery()
    stereo()
