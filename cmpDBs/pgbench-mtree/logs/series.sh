#!/bin/bash
# Series of phases for the blockmap test; each line of STEPS:
#   rate NAME RATE CLIENTS SECS          change the load only
#   run NAME RATE SECS [VAR=VALUE ...]   new ACE run (build again) with settings
#   scen NAME SECS ARGS...               scenario step, then wait SECS
cd "$(dirname "$0")/.." || exit 1
P=logs/phases.txt
mark() { echo "$1 $2 $(date +%s)" >> $P; }
while read -r kind name a b c rest; do
    [ -z "$kind" ] && continue
    case $kind in
    rate) mark "$name" start; ACE_MODE=blockmap RATE=$a CLIENTS=$b ./rate.sh > logs/step-$name.log 2>&1 < /dev/null; sleep "$c"; mark "$name" end ;;
    run) mark "$name" prep
         { NO_CHECK=1 ./stop.sh; logs/catchup.sh 1500; } > logs/step-$name.log 2>&1 < /dev/null
         mark "$name" start; env ACE_MODE=blockmap RATE=$a $c $rest ./run.sh >> logs/step-$name.log 2>&1 < /dev/null; sleep "$b"; mark "$name" end ;;
    scen) mark "$name" start; ACE_MODE=blockmap ./scenario.sh $b $c $rest > logs/step-$name.log 2>&1 < /dev/null; sleep "$a"; mark "$name" end ;;
    esac
done < "${1:?steps file}"
echo "SERIES-DONE $(date +%s)" >> $P
