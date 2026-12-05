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

function configure_zram_parameters() {
	if [ ! -e /sys/block/zram0/comp_algorithm ] || [ ! -e /sys/block/zram0/disksize ]; then
		log -t ZRAM -p e "zram0 未就绪，跳过交换空间初始化"
		return 1
	fi

	if echo zstdp > /sys/block/zram0/comp_algorithm; then
		zram_algorithm=zstdp
		log -t ZRAM -p i "使用 zstdp 压缩算法"
	elif echo zstd > /sys/block/zram0/comp_algorithm; then
		zram_algorithm=zstd
		log -t ZRAM -p i "zstdp 不可用，使用 zstd 压缩算法"
	else
		log -t ZRAM -p e "zstdp 和 zstd 均不可用，跳过交换空间初始化"
		return 1
	fi

	if [ -f /sys/block/zram0/use_dedup ]; then
		echo 1 > /sys/block/zram0/use_dedup
	fi

	if ! echo 17179869184 > /sys/block/zram0/disksize; then
		if [ "$zram_algorithm" != "zstdp" ]; then
			log -t ZRAM -p e "设置 zram0 为 16 GiB 失败"
			return 1
		fi

		log -t ZRAM -p w "zstdp 初始化失败，切换到 zstd 并重试一次"
		if ! echo zstd > /sys/block/zram0/comp_algorithm; then
			log -t ZRAM -p e "切换到 zstd 压缩算法失败"
			return 1
		fi
		zram_algorithm=zstd
		if ! echo 17179869184 > /sys/block/zram0/disksize; then
			log -t ZRAM -p e "使用 zstd 重试设置 zram0 为 16 GiB 仍然失败"
			return 1
		fi
	fi

	# SLAB_STORE_USER 会增加 zram 的句柄和页元数据开销。
	if [ -e /sys/kernel/slab/zs_handle ]; then
		echo 0 > /sys/kernel/slab/zs_handle/store_user
	fi
	if [ -e /sys/kernel/slab/zspage ]; then
		echo 0 > /sys/kernel/slab/zspage/store_user
	fi

	if ! mkswap /dev/block/zram0; then
		log -t ZRAM -p e "为 zram0 创建交换签名失败"
		return 1
	fi
	if ! swapon /dev/block/zram0 -p 32758; then
		log -t ZRAM -p e "启用 zram0 交换空间失败"
		return 1
	fi
}

function configure_read_ahead_kb_values() {
	MemTotalStr=`cat /proc/meminfo | grep MemTotal`
	MemTotal=${MemTotalStr:16:8}

	dmpts=$(ls /sys/block/*/queue/read_ahead_kb | grep -e dm -e mmc -e sd)
	# dmpts holds below read_ahead_kb nodes if exists:
	# /sys/block/dm-0/queue/read_ahead_kb to /sys/block/dm-10/queue/read_ahead_kb
	# /sys/block/sda/queue/read_ahead_kb to /sys/block/sdh/queue/read_ahead_kb

	# Set 128 for <= 4GB &
	# set 512 for >= 5GB targets.
	if [ $MemTotal -le 4194304 ]; then
		ra_kb=128
	else
		ra_kb=512
	fi
	if [ -f /sys/block/mmcblk0/bdi/read_ahead_kb ]; then
		echo $ra_kb > /sys/block/mmcblk0/bdi/read_ahead_kb
	fi
	if [ -f /sys/block/mmcblk0rpmb/bdi/read_ahead_kb ]; then
		echo $ra_kb > /sys/block/mmcblk0rpmb/bdi/read_ahead_kb
	fi
	for dm in $dmpts; do
		if [ `cat $(dirname $dm)/../removable` -eq 0 ]; then
			echo $ra_kb > $dm
		fi
	done
}

function configure_thp() {
	## Goal is to allow all allocations to use THP whilst minimizing allocaiton delays
	# Allow all eligibe page faults to use THP
	echo always > /sys/kernel/mm/transparent_hugepage/enabled
	# Prevent page faults on THP-elgible VMAs from causing reclaim or compaction
	echo never > /sys/kernel/mm/transparent_hugepage/defrag

	## Goal is to make khugepaged as inert as possible using the below settings
	# Prevent khugepaged from doing reclaim or compaction
	echo 0 > /sys/kernel/mm/transparent_hugepage/khugepaged/defrag
	# Minimize the number of pages that khugepaged will scan
	echo 1 > /sys/kernel/mm/transparent_hugepage/khugepaged/pages_to_scan
	# Maximize the amount of time that khugepaged is asleep for
	echo 4294967295 > /sys/kernel/mm/transparent_hugepage/khugepaged/scan_sleep_millisecs
	echo 4294967295 > /sys/kernel/mm/transparent_hugepage/khugepaged/alloc_sleep_millisecs
	# Restrict khugepaged promotions as much as possible. Only allow khugepaged to promote
	# if all pages in a VMA are (1) not invalid PTEs, (2) not swapped out PTEs, (3) not
	# shared PTEs.
	echo 0 > /sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_none
	echo 0 > /sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_swap
	echo 0 > /sys/kernel/mm/transparent_hugepage/khugepaged/max_ptes_shared
}

function configure_vm_params() {
	MemTotalStr=`cat /proc/meminfo | grep MemTotal`
	MemTotal=${MemTotalStr:16:8}
	let RamSizeGB="( $MemTotal / 1048576 ) + 1"
	DeviceName=`getprop ro.product.device`

	# Set the min_free_kbytes and watermark_scale_factor
	if [ $RamSizeGB -gt 12 ] && [ $RamSizeGB -le 16 ]; then
		if [ "$DeviceName" == "nezha" ] || [ "$DeviceName" == "popsicle" ] || [ "$DeviceName" == "pudding" ] || [ "$DeviceName" == "pandora" ] || [ "$DeviceName" == "myron" ] || [ "$DeviceName" == "songyuan" ] || [ "$DeviceName" == "byron" ]; then
			# 16GB
			MinFreeKbytes=13252
			WatermarkScale=37
		else
			# 16GB
			MinFreeKbytes=11584
			WatermarkScale=30
		fi
	elif [ $RamSizeGB -gt 8 ] && [ $RamSizeGB -le 12 ]; then
        	if [ "$DeviceName" == "nezha" ] || [ "$DeviceName" == "popsicle" ] || [ "$DeviceName" == "pudding" ] || [ "$DeviceName" == "pandora" ] || [ "$DeviceName" == "myron" ] || [ "$DeviceName" == "songyuan" ] || [ "$DeviceName" == "byron" ]; then
			# 12GB
			MinFreeKbytes=13252
			WatermarkScale=47
		else
			# 12GB
			MinFreeKbytes=11584
			WatermarkScale=30
		fi
        elif [ $RamSizeGB -gt 6 ] && [ $RamSizeGB -le 8 ]; then
		# 8GB
			if [ "$DeviceName" == "shuntian" ];then
				MinFreeKbytes=11584
				WatermarkScale=65
			else
				MinFreeKbytes=11584
				WatermarkScale=40
                        fi
	elif [ $RamSizeGB -gt 3 ] && [ $RamSizeGB -le 6 ]; then
		# 4GB, 6GB
		MinFreeKbytes=8192
		WatermarkScale=50
	elif [ $RamSizeGB -gt 1 ] && [ $RamSizeGB -le 3 ]; then
		# 2GB, 3GB
		MinFreeKbytes=5792
		WatermarkScale=50
	else
		# 1GB
		MinFreeKbytes=4096
		WatermarkScale=60
	fi

	echo $MinFreeKbytes  > /proc/sys/vm/min_free_kbytes
	echo $WatermarkScale > /proc/sys/vm/watermark_scale_factor
	# We store min_free_kbytes into a vendor property so that the PASR
	# HAL can read and set the value for it.
	setprop vendor.memory.min_free_kbytes $MinFreeKbytes
}

function configure_memory_parameters() {
	# Set Memory parameters.

	configure_zram_parameters
	configure_read_ahead_kb_values
	configure_thp
	# Enabling or disabling thp will reset the value of min_free_kbytes
	# Call configure_vm_params after THP configuration
	configure_vm_params

	echo 100 > /proc/sys/vm/swappiness

	# Disable periodic kcompactd wakeups. We do not use THP, so having many
	# huge pages is not as necessary.
	echo 0 > /proc/sys/vm/compaction_proactiveness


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

	extra_free_kbytes_backup_enable=`getprop persist.vendor.spc.mi_extra_free_enable`
	MIN_PERCPU_PAGELIST_HIGH_FRACTION=8

	if [ "true" = ${extra_free_kbytes_backup_enable} ]; then
		echo 10 > /proc/sys/vm/watermark_scale_factor
		echo `cat /proc/sys/vm/min_free_kbytes` " 10 -1" > /sys/kernel/mi_wmark/extra_free_kbytes
		cat /proc/sys/vm/lowmem_reserve_ratio > /proc/sys/vm/lowmem_reserve_ratio

		percpu_pagelist_high_fraction=`cat /proc/sys/vm/percpu_pagelist_high_fraction`
		new_percpu_pagelist_high_fraction=${percpu_pagelist_high_fraction}
		[ ${percpu_pagelist_high_fraction} -lt ${MIN_PERCPU_PAGELIST_HIGH_FRACTION} ] && new_percpu_pagelist_high_fraction=${MIN_PERCPU_PAGELIST_HIGH_FRACTION}
		let new_percpu_pagelist_high_fraction++
		echo ${new_percpu_pagelist_high_fraction} > /proc/sys/vm/percpu_pagelist_high_fraction
		# trirgger zone_pcp_update under a same percpu_pagelist_high_fraction
		echo ${percpu_pagelist_high_fraction} > /proc/sys/vm/percpu_pagelist_high_fraction
	fi
}

configure_memory_parameters
