"""Independent reference for GDDR5 data bus inversion and the EDC CRC (JESD212C.01 sections 7.11, 7.12).

A 256-bit burst is 8 beats of 32 DQ; bit (beat*32 + lane*8 + k) is DQ(lane*8+k) in that beat. The DBI
vector has one bit per (beat, lane), index beat*4 + lane, and it is the level of the DBI_n pin
(0 = the byte is inverted). Both are written from the standard's text, not from the RTL.
"""

POLY = 0x07            # x^8 + x^2 + x + 1 (the x^8 term is implicit)


def dbi_encode_byte(b):
    """Return (byte on the bus, DBI_n level): invert when more than four bits are 0."""
    zeros = 8 - bin(b & 0xFF).count("1")
    return ((~b) & 0xFF, 0) if zeros > 4 else (b & 0xFF, 1)


def dbi_encode(word):
    out, dbi = 0, 0
    for beat in range(8):
        for lane in range(4):
            sh = beat * 32 + lane * 8
            e, n = dbi_encode_byte((word >> sh) & 0xFF)
            out |= e << sh
            dbi |= n << (beat * 4 + lane)
    return out, dbi


def dbi_decode(bus, dbi):
    out = 0
    for beat in range(8):
        for lane in range(4):
            sh = beat * 32 + lane * 8
            b = (bus >> sh) & 0xFF
            if not (dbi >> (beat * 4 + lane)) & 1:
                b ^= 0xFF
            out |= b << sh
    return out


def crc8(bits):
    """CRC of a list of bits, first bit first, seed 0 (long division by x^8+x^2+x+1)."""
    c = 0
    for b in bits:
        fb = ((c >> 7) & 1) ^ b
        c = (c << 1) & 0xFF
        if fb:
            c ^= POLY
    return c


def lane_crc(bus, dbi, lane):
    """CRC of one byte lane: 72 bits, D[k*8+t] = DQ k in beat t, D[64+t] = DBI_n in beat t.
    The standard's convention is that the first serial bit is D[71]."""
    d = [0] * 72
    for t in range(8):
        byte = (bus >> (t * 32 + lane * 8)) & 0xFF
        for k in range(8):
            d[k * 8 + t] = (byte >> k) & 1
        d[64 + t] = (dbi >> (t * 4 + lane)) & 1
    return crc8(d[::-1])


def burst_crc(bus, dbi):
    """The four lane CRCs of a burst as 32 bits: lane l in bits 8l+7:8l. `dbi` is the DBI_n vector
    on the bus; pass all ones when DBI is disabled (the standard assumes ones then)."""
    return sum(lane_crc(bus, dbi, l) << (8 * l) for l in range(4))


ALL_ONES_DBI = 0xFFFFFFFF


def edc_halves(crc32):
    """EDC pins in the two cycles of a burst. Cycle k, index beat*4 + lane (beat 0..3): the lane
    CRC bit X(4k + beat) (X0 first, X(i) = bit i of the CRC)."""
    out = []
    for k in range(2):
        v = 0
        for beat in range(4):
            for lane in range(4):
                v |= ((crc32 >> (8 * lane + 4 * k + beat)) & 1) << (beat * 4 + lane)
        out.append(v)
    return out


def edc_join(first, second):
    """Inverse of edc_halves."""
    crc = 0
    for k, v in enumerate((first, second)):
        for beat in range(4):
            for lane in range(4):
                crc |= ((v >> (beat * 4 + lane)) & 1) << (8 * lane + 4 * k + beat)
    return crc
