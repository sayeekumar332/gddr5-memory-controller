from pyuvm import ConfigDB, uvm_env

from uvm_agent import HostAgent
from uvm_coverage import CycleCoverage, RequestCoverage
from uvm_data import DataCoverage, DataScoreboard
from uvm_life import LifeAgent, LifeChecker, LifeCoverage
from uvm_scoreboard import TopScoreboard


class TopEnv(uvm_env):
    """Host agent plus either the request-level scoreboard and coverage (no lifecycle blocks in the
    configuration) or, when init, low power or training is enabled, the lifecycle agent, checker and
    coverage (see uvm_life.py for what that checks and what it does not)."""

    def build_phase(self):
        bfm = ConfigDB().get(self, "", "bfm")
        # Refresh alone also selects the lifecycle checker: the request-level plan model does not
        # know about refresh and PREALL commands.
        self.lifecycle = bool(bfm.param("INIT_EN") or bfm.param("POWER_EN")
                              or bfm.param("WCK_TRAIN_EN") or bfm.param("REFRESH_EN"))
        self.agent = HostAgent("agent", self)
        self.has_data = bfm.has_data
        if self.has_data:
            self.data = DataScoreboard("data", self)
            self.data_cov = DataCoverage("data_cov", self)
        if self.lifecycle:
            self.life = LifeAgent("life", self)
            self.checker = LifeChecker("checker", self)
            self.life_cov = LifeCoverage("life_cov", self)
        else:
            self.sb = TopScoreboard("sb", self)
            self.req_cov = RequestCoverage("req_cov", self)
            self.cyc_cov = CycleCoverage("cyc_cov", self)

    def connect_phase(self):
        if self.has_data:
            self.agent.monitor.ap.connect(self.data.analysis_export)
            self.data.ev_ap.connect(self.data_cov.analysis_export)
        if self.lifecycle:
            self.agent.monitor.ap.connect(self.checker.analysis_export)
            self.checker.ev_ap.connect(self.life_cov.analysis_export)
        else:
            self.agent.monitor.ap.connect(self.sb.analysis_export)
            self.agent.monitor.ap.connect(self.cyc_cov.analysis_export)
            self.sb.req_ap.connect(self.req_cov.analysis_export)

    def idle(self):
        base = (self.checker if self.lifecycle else self.sb).idle()
        return base and (not self.has_data or self.data.idle())
