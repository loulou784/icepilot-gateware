#!/bin/sh
# Place and route with a seed sweep: try each seed until the core clock meets
# the target frequency (48 MHz plus a margin), keep the first that does.
#   pnr-sweep.sh <json> <asc> <pcf> <target MHz> <log prefix> <seeds...>
set -e
json=$1; asc=$2; pcf=$3; target=$4; log=$5
shift 5
for seed in "$@"; do
    nextpnr-ice40 --u4k --package sg48 --pcf "$pcf" --json "$json" --asc "$asc.tmp" \
        --freq "$target" --seed "$seed" --log "$log-seed$seed.log" -q || continue
    fmax=$(grep "Max frequency for clock" "$log-seed$seed.log" | tail -n 1 | sed -E 's/.*: ([0-9.]+) MHz.*/\1/')
    echo "seed $seed: $fmax MHz (target $target MHz)"
    if awk -v f="$fmax" -v t="$target" 'BEGIN { exit !(f >= t) }'; then
        mv "$asc.tmp" "$asc"
        cp "$log-seed$seed.log" "$log.log"
        echo "$seed" > "$asc.seed"
        exit 0
    fi
done
echo "no seed in '$*' reaches $target MHz" >&2
exit 1
