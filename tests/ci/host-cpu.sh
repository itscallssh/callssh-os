#!/usr/bin/env bash
# The runner's CPU, as one row of the ISO E2E's timings.tsv: the VMs use
# the host's CPU (-cpu host, tests/e2e/host-lib.sh), so the same code runs
# a minute or more slower on one runner CPU than on another (an AMD EPYC
# 7763 against an Intel Xeon 6975P-C: 1044 s against 897 s for the install
# job). With this row a run's seconds are compared only with runs on the
# same CPU class (tests/ci/speed-summary.py).
#
#   tests/ci/host-cpu.sh
#
# Prints: cpu<TAB>CLASS<TAB>CORES<TAB>MODEL. MODEL is the kernel's model
# name; CLASS is MODEL without the marks, the core count and the clock
# ("AMD EPYC 7763 64-Core Processor" -> "AMD EPYC 7763",
# "Intel(R) Xeon(R) Platinum 8370C CPU @ 2.80GHz" -> "Intel Xeon Platinum
# 8370C"); CORES the logical CPUs. The second field is never a number, so
# a reader of VM rows (NAME, SECONDS, ended|timeout) passes over it.
# CPUINFO names another file than /proc/cpuinfo (the tests).
set -uo pipefail

info=${CPUINFO:-/proc/cpuinfo}
model=$(awk -F: '/^model name[[:space:]]*:/ { sub(/^[[:space:]]+/, "", $2); print $2; exit }' "$info" 2>/dev/null)
cores=$(grep -c '^processor[[:space:]]*:' "$info" 2>/dev/null)
[[ $cores =~ ^[1-9][0-9]*$ ]] || cores=$(nproc 2>/dev/null || echo 0)
model=$(tr '\t' ' ' <<<"${model:-}" | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//')
class=$(sed -E 's/\((R|r|TM|tm)\)//g; s/ @ .*$//; s/ [0-9]+-Core Processor$//; s/ (CPU|Processor)$//
    s/[[:space:]]+/ /g; s/^ //; s/ $//' <<<"$model")
[[ -n $model ]] || model=unknown
[[ -n $class ]] || class=unknown
[[ ! $class =~ ^[0-9]+$ ]] || class="cpu $class"
printf 'cpu\t%s\t%s\t%s\n' "$class" "$cores" "$model"
