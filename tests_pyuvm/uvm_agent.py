"""Host agent: sequencer, driver, and the monitor that publishes one CycleTxn per cycle."""

from cocotb.triggers import RisingEdge
from pyuvm import (ConfigDB, uvm_analysis_port, uvm_component, uvm_driver, uvm_monitor,
                   uvm_sequencer)


class HostDriver(uvm_driver):
    def build_phase(self):
        self.bfm = ConfigDB().get(self, "", "bfm")

    async def run_phase(self):
        while True:
            item = await self.seq_item_port.get_next_item()
            await self.bfm.send(item)
            for _ in range(item.gap):
                await RisingEdge(self.bfm.dut.clk)
            self.seq_item_port.item_done()


class TopMonitor(uvm_monitor):
    """Passes every sampled cycle on to the scoreboard and the coverage collectors."""

    def build_phase(self):
        self.bfm = ConfigDB().get(self, "", "bfm")
        self.ap = uvm_analysis_port("ap", self)

    def start_of_simulation_phase(self):
        self.bfm.subscribe(self.ap.write)


class HostAgent(uvm_component):
    def build_phase(self):
        self.seqr = uvm_sequencer("seqr", self)
        self.driver = HostDriver("driver", self)
        self.monitor = TopMonitor("monitor", self)

    def connect_phase(self):
        self.driver.seq_item_port.connect(self.seqr.seq_item_export)
