#!/usr/bin/env bash
# The SystemVerilog benches: bus manager, LSU, multi-transfer writeback, the
# exception memory port and the cycle counter.  usage: sv/run.sh [bench ...]
set -u
cd "$(dirname "$0")/.."
build=sim_build/sv
mkdir -p $build
benches=${*:-$(ls sv/*.sv | xargs -n1 basename | sed 's/\.sv$//')}
rtl="host/config_defines.vh ../src/ahb_pkg.sv ../src/cpu_pkg.sv
     $(ls ../src/*.sv | grep -v '_pkg\.sv$') $(ls host/*.sv sv/support/*.sv)"
failed=0
for b in $benches; do
  if ! iverilog -g2012 -DSIM -I host -s $b -o $build/$b $rtl sv/$b.sv > $build/$b.log 2>&1; then
    echo "FAIL  $b (does not build: test/$build/$b.log)"; failed=1; continue
  fi
  if (cd $build && vvp -N $b > $b.log 2>&1) && grep -q PASS $build/$b.log &&
     ! grep -qE '(^|[^A-Za-z])(FAIL|FATAL|ERROR:)' $build/$b.log; then
    echo "PASS  $b"
  else
    echo "FAIL  $b (see test/$build/$b.log)"; failed=1
  fi
done
exit $failed
