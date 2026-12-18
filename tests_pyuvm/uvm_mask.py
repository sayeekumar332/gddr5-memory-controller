"""Write-mask checks shared by the request-level scoreboard and the lifecycle checker.

Everything is derived from the host side and the standard, not from the RTL:
  * the mask of each accepted write is queued in request order;
  * a write command takes the oldest queued mask; its name must be WOM (no bit set), WDM (byte 0 =
    byte 1 and byte 2 = byte 3 in every beat) or WSM, with the A suffix under auto-precharge, and
    WSM only when `MASK_FORCE_WSM` is 1 and the mask is not zero;
  * `mask_busy` is high in exactly the 1 (WDM) or 2 (WSM) cycles after the command, and no command
    is on the bus then;
  * the pins one cycle after a mask_busy cycle equal the mask cycle of the standard
    (test_cmd_enc.expected_mask_cycle) for the payload of that cycle.
With WMASK_EN = 0 the same checks run with all masks 0: no mask cycle may ever appear.
"""

from collections import deque

from test_cmd_enc import expected_mask_cycle
from test_ctrl_top import mask_class, mask_payloads

WRITE_NAMES = ("WOM", "WOMA", "WSM", "WSMA", "WDM", "WDMA")
NORMAL = {"WSM": "WOM", "WDM": "WOM", "WSMA": "WOMA", "WDMA": "WOMA"}


def norm(name):
    """Write commands compare equal whatever their mask class (the class is checked here)."""
    return NORMAL.get(name, name)


class MaskTracker:
    def __init__(self, bfm):
        self.en = bfm.param("WMASK_EN") != 0
        self.force = bfm.param("MASK_FORCE_WSM") != 0
        self.ap = bfm.param("AUTO_PRECHARGE") != 0
        self.abi_low = bfm.param("ABI_MAX_LOW")
        self.masks = deque()           # masks of accepted writes whose command is not yet seen
        self.due = deque()             # payloads of the mask cycles still to come
        self.prev = None               # (payload, abi) of the previous cycle if it was a mask cycle
        self.counts = {"WOM": 0, "WDM": 0, "WSM": 0, "busy": 0}
        self.log = []                  # (command cycle, name, mask) of every write

    def step(self, t, name, error):
        """One cycle. `name` is the name of the command on the bus (None when there is none).
        Returns the expected pins of this cycle if the previous cycle was a mask cycle, else None."""
        now = t.cycle
        exp = None
        if self.prev is not None:
            exp = expected_mask_cycle(self.prev[0], self.prev[1], abi_max_low=self.abi_low)
        self.prev = None
        busy = bool(self.due)
        if bool(t.mask_busy) != busy:
            error(now, f"mask_busy {t.mask_busy}, expected {int(busy)}")
        if busy:
            self.counts["busy"] += 1
            if t.valid:
                error(now, f"command {name} in a mask cycle")
            self.prev = (self.due.popleft(), t.abi)
        if t.valid and name in WRITE_NAMES:
            if not self.masks:
                error(now, "write command with no accepted write")
                mask = 0
            else:
                mask = self.masks.popleft()
            want = mask_class(mask, self.force) + ("A" if self.ap else "")
            if name != want:
                error(now, f"write issued as {name}, expected {want} for mask {mask:#010x}")
            self.counts[mask_class(mask, self.force)] += 1
            self.log.append((now, name, mask))
            self.due = deque(mask_payloads(name, mask)) if name[1:3] in ("DM", "SM") else deque()
        if t.accepted and t.h_write:
            self.masks.append(t.wmask)
        return exp

    def idle(self):
        return not self.masks and not self.due
