#!/bin/sh
# [INPUT]: 由 /etc/init.d/packet_steering 在开机及 network/firewall/iface 重载时传入 $1（0=恢复默认平衡并清 RPS；1/2/空=启用双核硬中断与 NAPI 固定分核并关闭 RPS）；测试环境支持通过 PROC_ROOT / SYS_ROOT 覆写虚拟根路径
# [OUTPUT]: 在 SEED AC2 双核 MT7981B 上将 15100000.ethernet TX IRQ+NAPI 固定到 CPU0、RX IRQ+NAPI 固定到 CPU1 并关闭 eth0/eth1 及 VLAN 子接口 RPS/RFS 跨核抖动
# [POS]: openwrt-ac2-25 平台专属包转发中断分核钩子，覆盖通用 /usr/libexec/network/packet-steering.uc
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

MODE="${1:-1}"
PROC_ROOT="${PROC_ROOT:-/proc}"
SYS_ROOT="${SYS_ROOT:-/sys}"

# 仅在双核及以上平台启用分核绑定
CPU_CNT="$(grep -c '^processor[[:space:]]*:' "${PROC_ROOT}/cpuinfo" 2>/dev/null || echo 1)"
[ "${CPU_CNT:-1}" -ge 2 ] || exit 0

# 动态发现 15100000.ethernet 的两个硬中断（DTS 顺序：第 1 个为 TX 完成，第 2 个为 RX 到达）
ETH_IRQS="$(awk '/15100000\.ethernet/{sub(/:$/, "", $1); print $1}' "${PROC_ROOT}/interrupts" 2>/dev/null)"
TX_IRQ="$(printf '%s\n' "$ETH_IRQS" | sed -n '1p')"
RX_IRQ="$(printf '%s\n' "$ETH_IRQS" | sed -n '2p')"

# 动态发现 mtk_eth 的两个 NAPI 线程（纯 shell read，零额外 cat 子进程；按数字后缀升序：低=TX，高=RX）
NAPI_LIST=""
for p in "${PROC_ROOT}"/[0-9]*/comm; do
	[ -r "$p" ] || continue
	IFS= read -r comm < "$p" 2>/dev/null || continue
	case "$comm" in
		napi/mtk_eth-*)
			num="${comm#napi/mtk_eth-}"
			case "$num" in
				""|*[!0-9]*) continue ;;
			esac
			pid="${p#${PROC_ROOT}/}"
			pid="${pid%/comm}"
			NAPI_LIST="${NAPI_LIST}${num} ${pid}
"
			;;
	esac
done
SORTED_NAPI="$(printf '%s' "$NAPI_LIST" | sort -n | awk 'NF==2{print $2}')"
TX_NAPI="$(printf '%s\n' "$SORTED_NAPI" | sed -n '1p')"
RX_NAPI="$(printf '%s\n' "$SORTED_NAPI" | sed -n '2p')"

# 缺失双 IRQ 或双 NAPI 时保守退出且不强清 RPS，避免回退为无分流的单核态
if [ -z "$TX_IRQ" ] || [ -z "$RX_IRQ" ] || [ -z "$TX_NAPI" ] || [ -z "$RX_NAPI" ]; then
	logger -t packet-steering "AC2 split-IRQ skipped: missing eth IRQ/NAPI pair (irq=${TX_IRQ:-?}/${RX_IRQ:-?}, napi=${TX_NAPI:-?}/${RX_NAPI:-?})" 2>/dev/null || true
	exit 0
fi

aff_ok=1
if [ "$MODE" = "0" ]; then
	# MODE=0：恢复双核默认亲和（0-1）并关闭 RPS/RFS
	( [ -w "${PROC_ROOT}/irq/${TX_IRQ}/smp_affinity" ] && echo 3 > "${PROC_ROOT}/irq/${TX_IRQ}/smp_affinity" 2>/dev/null ) || aff_ok=0
	( [ -w "${PROC_ROOT}/irq/${RX_IRQ}/smp_affinity" ] && echo 3 > "${PROC_ROOT}/irq/${RX_IRQ}/smp_affinity" 2>/dev/null ) || aff_ok=0
	taskset -p -c 0-1 "$TX_NAPI" >/dev/null 2>&1 || aff_ok=0
	taskset -p -c 0-1 "$RX_NAPI" >/dev/null 2>&1 || aff_ok=0
else
	# MODE=1/2/空：固定分核（TX IRQ+NAPI -> CPU0，RX IRQ+NAPI -> CPU1）并关闭 RPS/RFS 消除跨核 IPI
	( [ -w "${PROC_ROOT}/irq/${TX_IRQ}/smp_affinity" ] && echo 1 > "${PROC_ROOT}/irq/${TX_IRQ}/smp_affinity" 2>/dev/null ) || aff_ok=0
	( [ -w "${PROC_ROOT}/irq/${RX_IRQ}/smp_affinity" ] && echo 2 > "${PROC_ROOT}/irq/${RX_IRQ}/smp_affinity" 2>/dev/null ) || aff_ok=0
	taskset -p -c 0 "$TX_NAPI" >/dev/null 2>&1 || aff_ok=0
	taskset -p -c 1 "$RX_NAPI" >/dev/null 2>&1 || aff_ok=0
fi

# 仅在双 IRQ 与双 NAPI 亲和全部成功设置后才清理 RPS/RFS，避免单边失败后沦为无分流单核态
if [ "$aff_ok" -ne 1 ]; then
	logger -t packet-steering "AC2 split-IRQ affinity write failed (mode=${MODE}); keeping existing RPS/RFS" 2>/dev/null || true
	exit 0
fi

# 清理 eth0/eth1 及 eth0.*/eth1.* VLAN 子接口的 RPS/RFS，避免残留非零跨核转发
[ -w "${PROC_ROOT}/sys/net/core/rps_sock_flow_entries" ] && echo 0 > "${PROC_ROOT}/sys/net/core/rps_sock_flow_entries" 2>/dev/null || true
for q in \
	"${SYS_ROOT}"/class/net/eth0/queues/rx-*/rps_cpus \
	"${SYS_ROOT}"/class/net/eth0.*/queues/rx-*/rps_cpus \
	"${SYS_ROOT}"/class/net/eth1/queues/rx-*/rps_cpus \
	"${SYS_ROOT}"/class/net/eth1.*/queues/rx-*/rps_cpus; do
	[ -w "$q" ] && echo 0 > "$q" 2>/dev/null || true
done
for q in \
	"${SYS_ROOT}"/class/net/eth0/queues/rx-*/rps_flow_cnt \
	"${SYS_ROOT}"/class/net/eth0.*/queues/rx-*/rps_flow_cnt \
	"${SYS_ROOT}"/class/net/eth1/queues/rx-*/rps_flow_cnt \
	"${SYS_ROOT}"/class/net/eth1.*/queues/rx-*/rps_flow_cnt; do
	[ -w "$q" ] && echo 0 > "$q" 2>/dev/null || true
done

exit 0
