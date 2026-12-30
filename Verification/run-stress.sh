#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
build=.build/Verification
mkdir -p "$build"
services="Thyco Monitor/Services"
audio=("$services"/Audio/*.swift)
flags=(-swift-version 5 -default-isolation MainActor -O -g -module-cache-path "$build/modules")

# 先以模拟设备测试音频回调，测试程序不会向真实设备写音量。
swiftc "${flags[@]}" "${audio[@]}" Verification/AudioHotPlugCheck.swift -o "$build/AudioHotPlugCheck"
"$build/AudioHotPlugCheck" 2000

# 在另一进程中只读访问真实服务。不要把两个入口或测试替身链接到应用。
swiftc "${flags[@]}" "${audio[@]}" \
    "$services"/{MachHost,MonitorUpdateScheduler,NetworkMonitor,CPUMonitor,SMCService,ByteFormatting,StorageMonitor,HardwareMonitor,MemoryMonitor,BatteryMonitor}.swift \
    Verification/ResourceStress.swift -o "$build/ResourceStress"
leaks --atExit -- "$build/ResourceStress" "${1:-all}" "${2:-1000}"
