#!/bin/bash
# Performance baseline (task 6.2): compare p95 latency pre/post migration.
# Usage: ./scripts/perf-baseline.sh <base-url> [duration]
URL=${1:?usage: perf-baseline.sh <base-url> [duration]}; DUR=${2:-30s}
command -v wrk >/dev/null || { echo "wrk required"; exit 1; }
echo "GET /services/products"; wrk -t4 -c32 -d "$DUR" --latency "$URL/services/products"
