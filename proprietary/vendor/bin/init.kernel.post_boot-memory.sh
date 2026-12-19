#=============================================================================
# Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
# All Rights Reserved.
# Confidential and Proprietary - Qualcomm Technologies, Inc.
#
# Copyright (c) 2009-2012, 2014-2019, The Linux Foundation. All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions are met:
#     * Redistributions of source code must retain the above copyright
#       notice, this list of conditions and the following disclaimer.
#     * Redistributions in binary form must reproduce the above copyright
#       notice, this list of conditions and the following disclaimer in the
#       documentation and/or other materials provided with the distribution.
#     * Neither the name of The Linux Foundation nor
#       the names of its contributors may be used to endorse or promote
#       products derived from this software without specific prior written
#       permission.
#
# THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
# AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
# IMPLIED WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
# NON-INFRINGEMENT ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT OWNER OR
# CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
# EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
# PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS;
# OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
# WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR
# OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF
# ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
#=============================================================================

thp=/sys/kernel/mm/transparent_hugepage
khugepaged=$thp/khugepaged

function write_node() {
	if ! echo "$2" > "$1"; then
		log -p e -t pudding-memory "无法向 $1 写入 $2"
		return 1
	fi
}

function configure_read_ahead_kb_values() {
	for bdi in /sys/block/mmcblk0/bdi /sys/block/mmcblk0rpmb/bdi; do
		if [ -f "$bdi/read_ahead_kb" ]; then
			write_node "$bdi/read_ahead_kb" 128
		fi
	done
	for block in /sys/block/dm-* /sys/block/mmcblk* /sys/block/sd*; do
		if [ -f "$block/queue/read_ahead_kb" ] && [ "$(cat "$block/removable")" = 0 ]; then
			write_node "$block/queue/read_ahead_kb" 128
		fi
	done
}

function configure_thp() {
	mode=madvise
	if ! read -r key total unit < /proc/meminfo || [ "$key" != MemTotal: ] || [ "$unit" != kB ]; then
		log -p e -t pudding-memory "无法读取 MemTotal，透明大页使用 madvise"
	elif [ "$total" -ge 10485760 ]; then
		mode=always
	fi
	write_node "$thp/enabled" "$mode"
	write_node "$thp/defrag" always
	write_node "$thp/shmem_enabled" within_size
	for size in 16 32 64 128 256 512 1024 2048; do
		for knob in enabled shmem_enabled; do
			node=$thp/hugepages-${size}kB/$knob
			if [ -f "$node" ]; then
				write_node "$node" inherit
			fi
		done
	done
	write_node "$thp/use_zero_page" 1
	write_node "$khugepaged/defrag" 1
	write_node "$khugepaged/max_ptes_none" 8
	write_node "$khugepaged/max_ptes_swap" 64
	write_node "$khugepaged/max_ptes_shared" 511
	write_node "$khugepaged/pages_to_scan" 65536
	write_node "$khugepaged/alloc_sleep_millisecs" 100
	write_node "$khugepaged/scan_sleep_millisecs" 100
}

function scan_after_unlock() {
	# 计数读取失败或扫描停滞时也要恢复休眠，避免持续占用 CPU。
	trap 'write_node "$khugepaged/scan_sleep_millisecs" 6000' EXIT
	trap 'exit 1' HUP INT TERM
	sleep 15 || return 1
	fast_scan=0
	SECONDS=0
	while [ "$SECONDS" -lt 30 ]; do
		if ! read -r scans < "$khugepaged/full_scans" || [[ "$scans" != +([0-9]) ]]; then
			log -p e -t pudding-memory "无法读取有效的 full_scans"
			return 1
		fi
		if [ "$scans" -ge 6 ]; then
			return 0
		fi
		if [ "$fast_scan" -eq 0 ]; then
			write_node "$khugepaged/scan_sleep_millisecs" 0 || return 1
			fast_scan=1
		fi
		sleep 1 || return 1
	done
	log -p w -t pudding-memory "快速扫描达到 30 秒上限"
}

function configure_memory_parameters() {
	configure_read_ahead_kb_values
	# 切换透明大页会重设 min_free_kbytes，水位必须最后配置。
	configure_thp
	write_node /sys/kernel/mm/lru_gen/enabled Y
	write_node /sys/kernel/mm/lru_gen/min_ttl_ms 1000
	write_node /proc/sys/vm/swappiness 100
	write_node /proc/sys/vm/compaction_proactiveness 20
	write_node /proc/sys/vm/dirty_ratio 5
	write_node /proc/sys/vm/dirty_background_ratio 2
	write_node /proc/sys/vm/dirtytime_expire_seconds 60
	write_node /proc/sys/vm/min_free_kbytes 65536
	write_node /proc/sys/vm/watermark_scale_factor 200
	# 系统 init 在启动 lmkd 前将该值清零。
	write_node /proc/sys/vm/watermark_boost_factor 15000
	setprop vendor.memory.min_free_kbytes 65536

	if [ -f /sys/devices/soc0/soc_id ]; then
		platformid=`cat /sys/devices/soc0/soc_id`
	fi


	#Set per-app max kgsl reclaim limit and per shrinker call limit
	if [ "$platformid" -eq 685 ] || [ "$platformid" -eq 727 ]; then
		if [ -f /sys/class/kgsl/kgsl/page_reclaim_per_call ]; then
			echo 19200 > /sys/class/kgsl/kgsl/page_reclaim_per_call
		fi
		if [ -f /sys/class/kgsl/kgsl/max_reclaim_limit ]; then
			echo 25600 > /sys/class/kgsl/kgsl/max_reclaim_limit
		fi
	else
		if [ -f /sys/class/kgsl/kgsl/page_reclaim_per_call ]; then
			echo 38400 > /sys/class/kgsl/kgsl/page_reclaim_per_call
		fi
		if [ -f /sys/class/kgsl/kgsl/max_reclaim_limit ]; then
			echo 51200 > /sys/class/kgsl/kgsl/max_reclaim_limit
		fi
	fi
}

if [ "$1" = scan ]; then
	scan_after_unlock
else
	configure_memory_parameters
fi
