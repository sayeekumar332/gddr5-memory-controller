#!/usr/bin/perl
# Collect the results that the test and synthesis runs leave on disk and print them as two Markdown tables.
#
#   scripts/report.pl                 tables for the current checkout
#   scripts/report.pl --check         exit 1 if a cocotb file has failures or a synthesis run is not equivalent
#
# Results files of mutation runs (results_data_m*.xml, written by tests_pyuvm/mutate.py's cocotb runs, where a failure is the
# wanted outcome) are skipped. The date column is the file's modification time, so a stale file is visible.
#
# It only reads: tests_cocotb/results_*.xml (cocotb), build/synth/<config>/{stat.txt,equiv.txt,mapped_stat.txt,sta.txt}
# (Yosys, OpenSTA). A file that is missing is shown as "-", never as a number. Core Perl only.
use strict;
use warnings;
use FindBin qw($Bin);
use File::Basename qw(basename);

my $check = grep { $_ eq '--check' } @ARGV;
my $root  = "$Bin/..";
my $bad   = 0;

# Whole contents of a file, or undef when it does not exist.
sub slurp {
    my ($path) = @_;
    open(my $fh, '<', $path) or return undef;
    local $/;
    my $text = <$fh>;
    close $fh;
    return $text;
}

# ---- cocotb: one row per results file --------------------------------------------------------
# Each <testsuite ... tests="N" failures="F" errors="E" skipped="S"> line carries the counts.
my @rows;
my ($sum_t, $sum_f, $sum_s) = (0, 0, 0);
for my $file (sort glob("$root/tests_cocotb/results_*.xml")) {
    next if basename($file) =~ /^results_data_m/;
    my $xml = slurp($file) // next;
    my ($tests, $fail, $err, $skip) = (0, 0, 0, 0);
    while ($xml =~ /<testsuite\b([^>]*)>/g) {
        my $attrs = $1;
        my %a = $attrs =~ /(\w+)="([^"]*)"/g;
        $tests += $a{tests}    // 0;
        $fail  += $a{failures} // 0;
        $err   += $a{errors}   // 0;
        $skip  += $a{skipped}  // 0;
    }
    my $name = basename($file, '.xml');
    $name =~ s/^results_//;
    my @t = localtime((stat $file)[9]);
    push @rows, [ $name, $tests, $fail + $err, $skip, sprintf('%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3]) ];
    $sum_t += $tests;
    $sum_f += $fail + $err;
    $sum_s += $skip;
}
$bad ||= $sum_f > 0;

print "## cocotb\n\n";
if (@rows) {
    print "| Run | Tests | Failed | Skipped | File date |\n|---|---:|---:|---:|---|\n";
    printf "| %s | %d | %d | %d | %s |\n", @$_ for @rows;
    printf "| **total (%d runs)** | **%d** | **%d** | **%d** | |\n", scalar(@rows), $sum_t, $sum_f, $sum_s;
} else {
    print "No tests_cocotb/results_*.xml found (run `make cocotb`).\n";
}

# ---- synthesis: one row per build/synth/<config> directory -----------------------------------
# Generic cells: "Number of cells" in stat.txt. Equivalence: "N are proven and M are unproven" in equiv.txt.
# Mapped cells and area: mapped_stat.txt. Slack: the "summary:" line that synth/sta.tcl prints.
print "\n## Synthesis\n\n";
my @cfg;
for my $dir (sort grep { -f "$_/stat.txt" } glob("$root/build/synth/*")) {
    my $name = basename($dir);
    my $gen   = slurp("$dir/stat.txt")        // '';
    my $eq    = slurp("$dir/equiv.txt")       // '';
    my $map   = slurp("$dir/mapped_stat.txt") // '';
    my $sta   = slurp("$dir/sta.txt")         // '';
    my $cells = $gen =~ /Number of cells:\s+(\d+)/ ? $1 : '-';
    my $equiv = '-';
    if ($eq =~ /(\d+) are proven and (\d+) are unproven/) {
        $equiv = $2 == 0 ? "proven ($1)" : "UNPROVEN $2";
        $bad = 1 if $2 != 0;
    }
    my $mcells = $map =~ /Number of cells:\s+(\d+)/       ? $1 : '-';
    my $area   = $map =~ /Chip area for module.*?:\s+([\d.]+)/ ? sprintf('%.0f', $1) : '-';
    my ($setup, $hold) = ('-', '-');
    if ($sta =~ /summary: period ([\d.]+) ns, setup slack (-?[\d.]+) ns, hold slack (-?[\d.]+) ns/) {
        ($setup, $hold) = ($2, $3);
        $setup .= " @ $1 ns";
    } elsif ($sta =~ /^worst slack max (-?[\d.]+)/m) {    # sta.txt written before the summary line existed (2 decimals)
        $setup = $1;
        $hold  = $sta =~ /^worst slack min (-?[\d.]+)/m ? $1 : '-';
    }
    push @cfg, [ $name, $cells, $equiv, $mcells, $area, $setup, $hold ];
}
if (@cfg) {
    print "| Config | Generic cells | Equivalence | Mapped cells | Area (um2) | Setup slack (ns) | Hold slack (ns) |\n";
    print "|---|---:|---|---:|---:|---:|---:|\n";
    printf "| %s | %s | %s | %s | %s | %s | %s |\n", @$_ for @cfg;
} else {
    print "No build/synth/*/stat.txt found (run `make synth`).\n";
}

exit($check && $bad ? 1 : 0);
