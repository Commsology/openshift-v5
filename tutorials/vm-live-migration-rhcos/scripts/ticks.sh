awk 'NR > 1 { g = $1 - p; if (g > m) m = g } { p = $1 } END { printf "ticks=%d longest_gap=%.2fs\n", NR, m }' /dev/shm/ticks
