"""Host request item and the address map (Python, written from the map definition).

`decode` and `encode` are inverses; tests_pyuvm/test_address_map.py checks that outside the
simulator. The scoreboard uses `decode`; sequences use `encode` to aim at a bank, row and column.
"""

from pyuvm import uvm_sequence_item


def decode(mode, xor, addr, col_w):
    """Flat address -> (bank, row, col)."""
    row = addr >> (col_w + 4)
    low = addr & ((1 << (col_w + 4)) - 1)
    if mode == 0:
        col, bank = low & ((1 << col_w) - 1), low >> col_w
    else:
        col = ((low >> 6) << 2) | (low & 3)
        b = (low >> 2) & 15
        bank = ((b & 3) << 2) | (b >> 2)
    if xor:
        bank ^= row & 3
    return bank, row, col


def encode(mode, xor, bank, row, col, col_w):
    """(bank, row, col) -> flat address."""
    field = bank ^ (row & 3) if xor else bank
    if mode == 0:
        low = (field << col_w) | col
    else:
        b = ((field & 3) << 2) | (field >> 2)
        low = ((col >> 2) << 6) | (b << 2) | (col & 3)
    return (row << (col_w + 4)) | low


class HostItem(uvm_sequence_item):
    """One host request: read or write at a flat address, then `gap` idle cycles."""

    def __init__(self, name="host_item", write=0, addr=0, gap=0, data=None, wmask=0):
        super().__init__(name)
        self.write = int(write)
        self.addr = int(addr)
        self.gap = int(gap)
        self.data = data      # 256-bit word of a write; None: the BFM picks a random word
        self.wmask = int(wmask)   # write mask, bit beat*4 + byte lane, 1 = inhibit (writes only)

    def __str__(self):
        return f"{'WR' if self.write else 'RD'} addr={self.addr:#x} gap={self.gap}"
