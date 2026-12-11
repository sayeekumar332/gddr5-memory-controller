"""encode/decode round trip (pytest, no simulator)."""

import itertools
import random

from uvm_items import decode, encode


def test_round_trip():
    rng = random.Random(1)
    for mode, xor, col_w in itertools.product((0, 1), (0, 1), (7, 8)):
        for _ in range(2000):
            bank, row, col = rng.randrange(16), rng.randrange(1 << 14), rng.randrange(1 << col_w)
            addr = encode(mode, xor, bank, row, col, col_w)
            assert decode(mode, xor, addr, col_w) == (bank, row, col)
