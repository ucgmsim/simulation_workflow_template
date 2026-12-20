#!/usr/bin/env bash
# Run a command with its memory bound strictly to the NUMA node(s) of the CPUs
# it is pinned to:
#
#   srun --cpu-bind=cores ... numa_bind.sh sw4 input.in
#
# A node's memory is often full of page cache from earlier jobs, and the kernel
# then hands out another node's memory rather than evicting the cache. On RCH a
# third of SW4's ranks ended up on remote memory and every rank waited on them.
# With --membind the kernel evicts cache on the local node instead.
#
# With RANK_LOG_DIR set, each rank also writes rank-<N>.txt there: its host,
# CPUs, NUMA binding and transparent huge page setting (SW4 asks for huge
# pages unless SW4_HUGEPAGES=0, and only gets them with THP enabled), then,
# from /usr/bin/time, its peak resident memory and times. Slurm's MaxRSS is
# a 30 s sample of the largest rank; this is every rank's true peak, to tie
# the outlier ranks to where they sit in the grid (SW4's verbose output
# prints each rank's index range).
set -euo pipefail

rank=${SLURM_PROCID:-${PMIX_RANK:-${OMPI_COMM_WORLD_RANK:-${PMI_RANK:-0}}}}
nodes=$(numactl --show | sed -n 's/^nodebind: *//p' | xargs | tr ' ' ',')

timed=("$@")
if [[ -n "${RANK_LOG_DIR:-}" ]]; then
    mkdir -p "$RANK_LOG_DIR"
    log="$RANK_LOG_DIR/rank-$rank.txt"
    {
        echo "rank $rank on $(hostname)"
        echo "cpus $(taskset -cp $$ | sed 's/.*: //')"
        numactl --show
        echo "thp $(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || echo unknown)"
    } > "$log" 2>&1 || true
    if [[ -x /usr/bin/time ]]; then
        timed=(/usr/bin/time -a -o "$log" -f "max_rss_kb %M\nelapsed_s %e\nuser_s %U\nsys_s %S\nmajor_faults %F\nvoluntary_switches %w\ninvoluntary_switches %c" "$@")
    fi
fi

if [[ -z "$nodes" ]]; then
    echo "numa_bind.sh: could not tell this process's NUMA nodes; running unbound" >&2
    exec "${timed[@]}"
fi
exec numactl --membind="$nodes" "${timed[@]}"
