from pyuvm import uvm_env

from uvm_agent import HostAgent
from uvm_coverage import CycleCoverage, RequestCoverage
from uvm_scoreboard import TopScoreboard


class TopEnv(uvm_env):
    def build_phase(self):
        self.agent = HostAgent("agent", self)
        self.sb = TopScoreboard("sb", self)
        self.req_cov = RequestCoverage("req_cov", self)
        self.cyc_cov = CycleCoverage("cyc_cov", self)

    def connect_phase(self):
        self.agent.monitor.ap.connect(self.sb.analysis_export)
        self.agent.monitor.ap.connect(self.cyc_cov.analysis_export)
        self.sb.req_ap.connect(self.req_cov.analysis_export)
