#!/usr/bin/env bash
# 为底部面板提供极简的内存与 CPU 占用状态（低开销，替代 xfce4-goodies）
mem_info=$(awk '/MemTotal:/ {t=$2} /MemAvailable:/ {a=$2} END {printf "%.1f/%.1fG", (t-a)/1048576, t/1048576}' /proc/meminfo 2>/dev/null || echo "N/A")
load_1m=$(awk '{print $1}' /proc/loadavg 2>/dev/null || echo "-")
echo "<txt> RAM ${mem_info} | Load ${load_1m} </txt>"
