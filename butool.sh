#!/usr/bin/env bash
# ==============================================================
#  小八工具箱 butool
#  精簡的 Linux 伺服器管理工具：系統資訊、更新維護、效能調校
#  支援：Debian / Ubuntu / RHEL / Rocky / Alma / CentOS / Fedora
#        （Alpine、Arch、openSUSE 為基本支援）
#
#  一行安裝：bash <(curl -sL 690818.xyz)
# ==============================================================

VERSION="1.2.1"
APP_NAME="小八工具箱"
INSTALL_PATH="/usr/local/bin/butool"
DEFAULT_SHORTCUT="bu"
QUICK_CMD="bash <(curl -sL 690818.xyz)"
LOG_FILE="/var/log/butool.log"
SYSCTL_TUNE="/etc/sysctl.d/90-butool-tune.conf"
SYSCTL_BBR="/etc/sysctl.d/91-butool-bbr.conf"
LIMITS_FILE="/etc/security/limits.d/90-butool.conf"
SYSTEMD_LIMITS="/etc/systemd/system.conf.d/90-butool.conf"
SWAPFILE="/swapfile"
CRON_TAG="# butool"

# 更新來源：放新版 butool.sh 的網址（例如 GitHub raw 或自己的網站）
# 可直接改這裡，或用「bu source 網址」寫入 /etc/butool/update_url（優先）
UPDATE_URL="https://raw.githubusercontent.com/aibluelin-ai/butool/refs/heads/main/butool.sh"
UPDATE_URL_FILE="/etc/butool/update_url"
UPDATE_CACHE="/var/cache/butool/latest"
WARN_PCT=80
CRIT_PCT=90

SELF="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "$0")"
export PATH="$PATH:/usr/sbin:/sbin"

# 用 bash <(curl -sL 網址) 執行時，腳本不是一般檔案，切換 sudo 後會讀不到。
# 這時先把完整腳本下載到暫存檔，再從暫存檔重新執行。
if [ ! -f "$SELF" ]; then
	_url="${BUTOOL_URL:-$UPDATE_URL}"
	_tmp="$(mktemp /tmp/butool.XXXXXX)"
	if [ -n "$_url" ] && { curl -fsSL "$_url" -o "$_tmp" 2>/dev/null || wget -qO "$_tmp" "$_url" 2>/dev/null; } \
		&& head -n1 "$_tmp" | grep -q '^#!.*bash' && bash -n "$_tmp" 2>/dev/null; then
		chmod 755 "$_tmp"
		if [ "$EUID" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
			exec sudo bash "$_tmp" "$@"
		fi
		exec bash "$_tmp" "$@"
	fi
	rm -f "$_tmp"
	echo "下載失敗，請確認這台主機可以連到 GitHub（raw.githubusercontent.com）。" >&2
	exit 1
fi
# 暫存檔執行結束後自動刪除
[[ "$SELF" == /tmp/butool.* ]] && trap 'rm -f "$SELF"' EXIT

# ---------- 顏色 ----------
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
	R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[34m'; M=$'\e[35m'
	C=$'\e[36m'; D=$'\e[2m'; BD=$'\e[1m'; N=$'\e[0m'
else
	R=""; G=""; Y=""; B=""; M=""; C=""; D=""; BD=""; N=""
fi

# ---------- 共用小工具 ----------
ok()   { echo -e "${G}✔${N} $*"; }
warn() { echo -e "${Y}!${N} $*"; }
err()  { echo -e "${R}✘${N} $*"; }
info() { echo -e "${C}›${N} $*"; }

line() { echo -e "${D}──────────────────────────────────────────────────────${N}"; }
hline() { echo -e "${C}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${N}"; }

MENU_MODE=0
title() {
	[ "$MENU_MODE" = 1 ] && clear 2>/dev/null
	hline
	echo -e "  ${BD}$1${N}"
	[ -n "$2" ] && echo -e "  ${D}$2${N}"
	hline
}

pause() {
	echo
	read -rsn1 -p "$(echo -e "${D}按任意鍵返回…${N}")"
	echo
}

# confirm "問題" [Y]  → 預設否；第二參數為 Y 時預設是
confirm() {
	local ans hint="[y/N]"
	[ "$2" = "Y" ] && hint="[Y/n]"
	read -r -p "$(echo -e "${Y}?${N} $1 $hint ")" ans
	[ -z "$ans" ] && [ "$2" = "Y" ] && return 0
	[[ "$ans" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# 計算顯示寬度（中文字算 2 格），與系統語系無關
dwidth() {
	local LC_ALL=C s="$1"
	local a="${s//[^ -~]/}"
	echo $(( ${#a} + (${#s} - ${#a}) * 2 / 3 ))
}

# pad "文字" 寬度
pad() {
	local w; w=$(dwidth "$1")
	local n=$(( $2 - w )); (( n < 0 )) && n=0
	printf "%s%*s" "$1" "$n" ""
}

kv() { echo -e "  ${C}$(pad "$1" 14)${N}$2"; }

log_action() {
	[ "$EUID" -eq 0 ] || return 0
	echo "$(date '+%F %T') [${SUDO_USER:-$(id -un)}] $*" >> "$LOG_FILE" 2>/dev/null
}

require_root() {
	if [ "$EUID" -ne 0 ]; then
		err "這個功能需要管理員權限，請用 sudo 執行。"
		return 1
	fi
}

has() { command -v "$1" >/dev/null 2>&1; }
cols() { if has column; then column -t; else cat; fi; }

detect_pm() {
	if   has apt-get; then PM=apt
	elif has dnf;     then PM=dnf
	elif has yum;     then PM=yum
	elif has apk;     then PM=apk
	elif has pacman;  then PM=pacman
	elif has zypper;  then PM=zypper
	else PM=unknown
	fi
}
detect_pm

pkg_install() {
	case $PM in
		apt)    DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" ;;
		dnf|yum) $PM install -y "$@" ;;
		apk)    apk add "$@" ;;
		pacman) pacman -S --noconfirm --needed "$@" ;;
		zypper) zypper -n install "$@" ;;
		*)      err "無法辨識套件管理程式"; return 1 ;;
	esac
}

os_name() {
	if [ -r /etc/os-release ]; then
		. /etc/os-release; echo "${PRETTY_NAME:-$NAME}"
	else
		uname -s
	fi
}

human() {
	awk -v b="$1" 'BEGIN{
		split("B KB MB GB TB PB",u," "); i=1
		while (b>=1024 && i<6) { b/=1024; i++ }
		if (i==1) printf "%d %s", b, u[i]; else printf "%.1f %s", b, u[i] }'
}

# ---------- 數據收集 ----------
cpu_usage() {
	local a b
	read -r -a a < <(grep '^cpu ' /proc/stat)
	sleep 0.5
	read -r -a b < <(grep '^cpu ' /proc/stat)
	local idle1=$(( a[4] + a[5] )) idle2=$(( b[4] + b[5] ))
	local t1=0 t2=0 i
	for i in 1 2 3 4 5 6 7 8; do t1=$(( t1 + a[i] )); t2=$(( t2 + b[i] )); done
	local dt=$(( t2 - t1 )) di=$(( idle2 - idle1 ))
	(( dt == 0 )) && { echo 0; return; }
	echo $(( (100 * (dt - di)) / dt ))
}

mem_stats() {   # 輸出：總量KB 使用KB 百分比
	awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2}
		END{u=t-a; printf "%d %d %d", t, u, (t>0?u*100/t:0)}' /proc/meminfo
}

swap_stats() {
	awk '/^SwapTotal:/{t=$2} /^SwapFree:/{f=$2}
		END{u=t-f; printf "%d %d %d", t, u, (t>0?u*100/t:0)}' /proc/meminfo
}

disk_root() {   # 輸出：總量 使用 百分比（bytes）
	df -P -B1 / 2>/dev/null | awk 'NR==2{gsub("%","",$5); print $2, $3, $5}'
}

uptime_text() {
	awk '{s=int($1); d=int(s/86400); h=int(s%86400/3600); m=int(s%3600/60);
		out=""; if(d>0) out=out d " 天 "; if(h>0) out=out h " 小時 "; out=out m " 分"; print out}' /proc/uptime
}

uptime_days() { awk '{print int($1/86400)}' /proc/uptime; }

net_totals() {  # 輸出：接收bytes 傳送bytes
	awk -F'[: ]+' 'NR>2 && $2!="lo" {rx+=$3; tx+=$11} END{printf "%.0f %.0f", rx, tx}' \
		<(sed 's/^ *//' /proc/net/dev | sed 's/^/ /')
}

local_ips() {
	if has ip; then
		ip -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | paste -sd' ' -
	else
		hostname -I 2>/dev/null
	fi
}

public_ip() {
	has curl || return
	curl -s4 --max-time 3 https://ifconfig.me 2>/dev/null || curl -s4 --max-time 3 https://api.ipify.org 2>/dev/null
}

pending_updates() {
	local n
	case $PM in
		apt) n=$(apt-get -s -o Debug::NoLocking=1 upgrade 2>/dev/null | grep -c '^Inst ') ;;
		dnf|yum) n=$(timeout 30 $PM -q -C check-update 2>/dev/null | grep -cE '^[[:alnum:]_.+-]+\.[[:alnum:]_]+[[:space:]]') ;;
		*) n="-" ;;
	esac
	echo "${n:--}"
}

reboot_needed() {
	if [ -f /var/run/reboot-required ]; then
		echo "是"
	elif has needs-restarting; then
		needs-restarting -r >/dev/null 2>&1; [ $? -eq 1 ] && echo "是" || echo "否"
	else
		echo "否"
	fi
}

failed_units() {
	has systemctl || { echo 0; return; }
	systemctl --failed --no-legend --plain 2>/dev/null | grep -c .
}

tune_mode() {
	local m
	m=$(grep -m1 '^# 調校模式:' "$SYSCTL_TUNE" 2>/dev/null | sed 's/^# 調校模式: *//')
	echo "${m:-未調校}"
}

pct_color() {
	if   (( $1 >= CRIT_PCT )); then echo -n "$R"
	elif (( $1 >= WARN_PCT )); then echo -n "$Y"
	else echo -n "$G"; fi
}

bar() {   # bar 百分比 [寬度]
	local p=$1 w=${2:-20} i out=""
	(( p > 100 )) && p=100
	local f=$(( p * w / 100 ))
	for ((i=0; i<w; i++)); do
		if (( i < f )); then out+="█"; else out+="░"; fi
	done
	echo -n "$(pct_color "$p")${out}${N} $(printf '%3d' "$1")%"
}

# ==============================================================
#  1. 系統總覽
# ==============================================================
show_info() {
	[ "$MENU_MODE" = 1 ] && title "系統總覽" "正在收集資料…"
	local cpu; cpu=$(cpu_usage)
	local pub; pub=$(public_ip)
	read -r mt mu mp <<< "$(mem_stats)"
	read -r st su sp <<< "$(swap_stats)"
	read -r dt du dp <<< "$(disk_root)"
	read -r rx tx <<< "$(net_totals)"
	local cores; cores=$(nproc 2>/dev/null || grep -c ^processor /proc/cpuinfo)
	local model; model=$(awk -F': *' '/^model name/{print $2; exit}' /proc/cpuinfo)
	[ -z "$model" ] && model=$(lscpu 2>/dev/null | awk -F': +' '/Model name/{print $2; exit}')
	local load; load=$(awk '{print $1" / "$2" / "$3}' /proc/loadavg)
	local cc qd
	cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
	qd=$(sysctl -n net.core.default_qdisc 2>/dev/null)
	local tz
	tz=$(timedatectl show -p Timezone --value 2>/dev/null)
	[ -z "$tz" ] && tz=$(date +%Z)
	local dns; dns=$(awk '/^nameserver/{printf "%s ", $2}' /etc/resolv.conf 2>/dev/null)
	local tcp; tcp=$(ss -tan 2>/dev/null | awk 'NR>1 && $1=="ESTAB"' | wc -l)

	title "系統總覽" "$(date '+%Y-%m-%d %H:%M:%S')"
	echo -e "  ${M}▍主機${N}"
	kv "主機名稱" "$(hostname)"
	kv "作業系統" "$(os_name)"
	kv "核心版本" "$(uname -r)  ($(uname -m))"
	kv "已開機" "$(uptime_text)"
	echo
	echo -e "  ${M}▍硬體${N}"
	kv "處理器" "${model:-未知}"
	kv "核心數" "${cores} 核"
	kv "實體記憶體" "$(human $((mt*1024)))"
	kv "根目錄磁碟" "$(human "$dt")"
	echo
	echo -e "  ${M}▍資源使用${N}"
	kv "CPU" "$(bar "$cpu")"
	kv "記憶體" "$(bar "$mp")  ${D}$(human $((mu*1024))) / $(human $((mt*1024)))${N}"
	if (( st > 0 )); then
		kv "虛擬記憶體" "$(bar "$sp")  ${D}$(human $((su*1024))) / $(human $((st*1024)))${N}"
	else
		kv "虛擬記憶體" "${D}未啟用${N}"
	fi
	kv "磁碟 /" "$(bar "$dp")  ${D}$(human "$du") / $(human "$dt")${N}"
	kv "系統負載" "$load  ${D}(1 / 5 / 15 分鐘)${N}"
	echo
	echo -e "  ${M}▍網路${N}"
	kv "內部 IP" "$(local_ips)"
	kv "外部 IP" "${pub:-${D}查詢失敗或無對外連線${N}}"
	kv "DNS" "${dns:-未設定}"
	kv "TCP 連線數" "$tcp"
	kv "累計流量" "接收 $(human "$rx")  ／  傳送 $(human "$tx")"
	kv "壅塞控制" "${cc:-?}  ${D}佇列 ${qd:-?}${N}"
	echo
	echo -e "  ${M}▍時間${N}"
	kv "時區" "$tz"
	kv "目前時間" "$(date '+%Y-%m-%d %H:%M:%S')"
}

# ==============================================================
#  2. 健康檢查（單行摘要，適合多台主機）
# ==============================================================
health_line() {
	local cpu; cpu=$(cpu_usage)
	read -r _ _ mp <<< "$(mem_stats)"
	read -r st _ sp <<< "$(swap_stats)"
	read -r _ _ dp <<< "$(disk_root)"
	local cores; cores=$(nproc 2>/dev/null || echo 1)
	local l1; l1=$(awk '{print $1}' /proc/loadavg)
	local upd; upd=$(pending_updates)
	local rb; rb=$(reboot_needed)
	local fu; fu=$(failed_units)

	# 其他接近滿的分割區
	local full
	full=$(df -P -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null \
		| awk -v w="$WARN_PCT" 'NR>1{gsub("%","",$5); if ($5+0>=w && $6!="/") printf "%s(%s%%) ", $6, $5}')

	local level=0
	local loadhigh; loadhigh=$(awk -v l="$l1" -v c="$cores" 'BEGIN{print (l>c)?1:0}')
	(( mp >= WARN_PCT || dp >= WARN_PCT || cpu >= WARN_PCT )) && level=1
	(( loadhigh == 1 )) && level=1
	[ "$rb" = "是" ] && (( level < 1 )) && level=1
	(( fu > 0 )) && level=1
	[ -n "$full" ] && level=1
	(( mp >= CRIT_PCT || dp >= CRIT_PCT )) && level=2

	local tag
	case $level in
		0) tag="${G}● 正常${N}" ;;
		1) tag="${Y}● 注意${N}" ;;
		2) tag="${R}● 警告${N}" ;;
	esac

	local swaptxt="未啟用"; (( st > 0 )) && swaptxt="$(pct_color "$sp")${sp}%${N}"
	local rbtxt="否"; [ "$rb" = "是" ] && rbtxt="${Y}是${N}"
	local futxt="$fu"; (( fu > 0 )) && futxt="${R}${fu}${N}"
	local loadtxt="$l1"; (( loadhigh == 1 )) && loadtxt="${Y}${l1}${N}"

	echo -e "$tag  ${BD}$(hostname)${N}  負載 ${loadtxt}/${cores}核  CPU $(pct_color "$cpu")${cpu}%${N}  記憶體 $(pct_color "$mp")${mp}%${N}  磁碟 $(pct_color "$dp")${dp}%${N}  Swap ${swaptxt}  開機 $(uptime_days) 天  待更新 ${upd}  需重開 ${rbtxt}  異常服務 ${futxt}  ${D}v$VERSION${N}"
	[ -n "$full" ] && echo -e "      ${Y}其他分割區用量偏高：${full}${N}"
	return 0
}

show_health() {
	title "健康檢查" "綠＝正常　黃＝注意　紅＝警告（門檻 ${WARN_PCT}% / ${CRIT_PCT}%）"
	echo
	health_line
	echo
	local fu; fu=$(failed_units)
	if (( fu > 0 )); then
		warn "異常的服務："
		systemctl --failed --no-legend --plain 2>/dev/null | awk '{print "    - "$1}'
	fi
	[ "$(reboot_needed)" = "是" ] && warn "系統有更新需要重新開機才會生效。"
	return 0
}

# ==============================================================
#  3. 套件更新
# ==============================================================
wait_pkg_lock() {
	[ "$PM" = "apt" ] || return 0
	local i=0
	while pgrep -x apt-get >/dev/null || pgrep -x apt >/dev/null || pgrep -x dpkg >/dev/null \
		|| pgrep -f unattended-upgr >/dev/null; do
		(( i == 0 )) && info "其他套件程序正在執行（可能是自動更新），等待中…"
		sleep 5; i=$((i + 5))
		if (( i >= 300 )); then
			err "等待超過 5 分鐘，請稍後再試，或用 ps aux | grep apt 檢查。"
			return 1
		fi
	done
	DEBIAN_FRONTEND=noninteractive dpkg --configure -a >/dev/null 2>&1
	return 0
}

do_update() {   # do_update normal|full|security
	require_root || return 1
	local mode=${1:-normal}
	local apt_opts=(-y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
	log_action "套件更新 ($mode)"
	info "開始更新（模式：$mode）"
	case $PM in
		apt)
			wait_pkg_lock || return 1
			export DEBIAN_FRONTEND=noninteractive
			apt-get update || { err "更新套件清單失敗，請檢查網路或軟體來源。"; return 1; }
			case $mode in
				full) apt-get "${apt_opts[@]}" dist-upgrade ;;
				security)
					if has unattended-upgrade; then
						unattended-upgrade -v
					else
						warn "未安裝 unattended-upgrades，改為一般更新。"
						apt-get "${apt_opts[@]}" upgrade
					fi ;;
				*) apt-get "${apt_opts[@]}" upgrade ;;
			esac ;;
		dnf|yum)
			if [ "$mode" = "security" ]; then $PM -y upgrade --security; else $PM -y upgrade; fi ;;
		apk) apk update && apk upgrade ;;
		pacman) pacman -Syu --noconfirm ;;
		zypper)
			zypper -n refresh
			case $mode in
				full) zypper -n dup ;;
				security) zypper -n patch --category security ;;
				*) zypper -n update ;;
			esac ;;
		*) err "無法辨識套件管理程式"; return 1 ;;
	esac
	local rc=$?
	echo
	if (( rc == 0 )); then ok "更新完成"; else err "更新過程有錯誤（代碼 $rc），請往上捲動查看訊息。"; fi
	[ "$(reboot_needed)" = "是" ] && warn "有核心或系統元件更新，建議找時間重新開機。"
	return $rc
}

list_updates() {
	require_root || return 1
	case $PM in
		apt) wait_pkg_lock && apt-get update -qq && apt list --upgradable 2>/dev/null | sed 1d ;;
		dnf|yum) $PM check-update ;;
		apk) apk update -q && apk version -l '<' ;;
		pacman) pacman -Sy >/dev/null && pacman -Qu ;;
		zypper) zypper -n list-updates ;;
	esac
	echo
	info "目前可更新套件數：$(pending_updates)"
}

auto_update_status() {
	case $PM in
		apt)
			if grep -qs 'Unattended-Upgrade "1"' /etc/apt/apt.conf.d/20auto-upgrades; then echo "已啟用"; else echo "未啟用"; fi ;;
		dnf|yum)
			if systemctl is-enabled dnf-automatic.timer >/dev/null 2>&1 \
				|| systemctl is-enabled dnf-automatic-install.timer >/dev/null 2>&1; then echo "已啟用"; else echo "未啟用"; fi ;;
		*) echo "不支援" ;;
	esac
}

auto_update_toggle() {
	require_root || return 1
	local st; st=$(auto_update_status)
	case $PM in
		apt)
			if [ "$st" = "已啟用" ]; then
				confirm "目前已啟用自動安全性更新，要停用嗎？" || return
				cat > /etc/apt/apt.conf.d/20auto-upgrades <<-'EOF'
				APT::Periodic::Update-Package-Lists "0";
				APT::Periodic::Unattended-Upgrade "0";
				EOF
				ok "已停用自動安全性更新"; log_action "停用自動安全性更新"
			else
				confirm "啟用每日自動安裝安全性更新？（不會自動重開機）" Y || return
				pkg_install unattended-upgrades || return 1
				cat > /etc/apt/apt.conf.d/20auto-upgrades <<-'EOF'
				APT::Periodic::Update-Package-Lists "1";
				APT::Periodic::Unattended-Upgrade "1";
				APT::Periodic::AutocleanInterval "7";
				EOF
				ok "已啟用，每天會自動安裝安全性更新"; log_action "啟用自動安全性更新"
			fi ;;
		dnf|yum)
			if [ "$st" = "已啟用" ]; then
				confirm "目前已啟用自動更新，要停用嗎？" || return
				systemctl disable --now dnf-automatic.timer dnf-automatic-install.timer 2>/dev/null
				ok "已停用"; log_action "停用自動安全性更新"
			else
				confirm "啟用每日自動安裝安全性更新？（不會自動重開機）" Y || return
				pkg_install dnf-automatic || return 1
				if [ -f /etc/dnf/automatic.conf ]; then
					sed -i 's/^upgrade_type *=.*/upgrade_type = security/; s/^apply_updates *=.*/apply_updates = yes/' /etc/dnf/automatic.conf
				fi
				systemctl enable --now dnf-automatic.timer 2>/dev/null \
					|| systemctl enable --now dnf-automatic-install.timer
				ok "已啟用"; log_action "啟用自動安全性更新"
			fi ;;
		*) warn "這個發行版暫不支援自動更新設定。" ;;
	esac
}

menu_update() {
	while true; do
		title "套件更新" "套件管理程式：$PM　　待更新：$(pending_updates)　　自動安全性更新：$(auto_update_status)"
		echo -e "   ${C}1${N}  一般更新          ${D}更新所有套件，不移除既有套件（建議）${N}"
		echo -e "   ${C}2${N}  完整更新          ${D}允許處理相依變動，例如新核心${N}"
		echo -e "   ${C}3${N}  只裝安全性更新"
		echo -e "   ${C}4${N}  查看可更新清單"
		echo -e "   ${C}5${N}  開啟／關閉自動安全性更新"
		line
		echo -e "   ${C}0${N}  返回"
		echo
		read -r -p "請選擇：" c
		case $c in
			1) do_update normal; pause ;;
			2) confirm "完整更新可能升級核心，確定執行？" && do_update full; pause ;;
			3) do_update security; pause ;;
			4) list_updates; pause ;;
			5) auto_update_toggle; pause ;;
			0|q) return ;;
		esac
	done
}

# ==============================================================
#  4. 系統清理
# ==============================================================
do_clean() {   # do_clean [保留天數] [-y]
	require_root || return 1
	local days=${1:-14}
	local before after
	before=$(df -P -B1 / | awk 'NR==2{print $3}')
	log_action "系統清理（日誌保留 ${days} 天）"

	info "移除不再需要的套件與快取…"
	case $PM in
		apt)
			wait_pkg_lock || return 1
			DEBIAN_FRONTEND=noninteractive apt-get -y autoremove --purge
			apt-get -y clean ;;
		dnf|yum) $PM -y autoremove; $PM clean all ;;
		apk) apk cache clean 2>/dev/null; rm -rf /var/cache/apk/* ;;
		pacman)
			local orphans; orphans=$(pacman -Qdtq 2>/dev/null)
			[ -n "$orphans" ] && pacman -Rns --noconfirm $orphans
			pacman -Sc --noconfirm ;;
		zypper) zypper -n clean --all ;;
	esac

	if has journalctl; then
		info "整理系統日誌（保留 ${days} 天、上限 500MB）…"
		journalctl --vacuum-time="${days}d" --vacuum-size=500M 2>&1 | tail -n 1
	fi

	info "刪除 ${days} 天前的已輪替舊日誌檔…"
	find /var/log -type f \( -name '*.gz' -o -name '*.[0-9]' -o -name '*.old' -o -name '*.xz' \) \
		-mtime +"$days" -delete 2>/dev/null

	after=$(df -P -B1 / | awk 'NR==2{print $3}')
	local freed=$(( before - after )); (( freed < 0 )) && freed=0
	echo
	ok "清理完成，釋放約 $(human "$freed")"
}

menu_clean() {
	title "系統清理" "不會動到網站資料、資料庫或設定檔"
	echo "  將執行："
	echo "   • 移除不再需要的套件（含舊核心）"
	echo "   • 清除套件下載快取"
	echo "   • 整理 systemd 日誌（依保留天數，上限 500MB）"
	echo "   • 刪除超過保留天數、已輪替壓縮的舊日誌檔"
	echo
	local days
	read -r -p "日誌要保留幾天？[預設 14] " days
	days=${days:-14}
	[[ "$days" =~ ^[0-9]+$ ]] || { err "請輸入數字"; pause; return; }
	confirm "確定開始清理？" Y && do_clean "$days"
	pause
}

# ==============================================================
#  5. 效能調校
# ==============================================================
bbr_status() {
	local cc; cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
	if [ "$cc" = "bbr" ]; then echo "已啟用"; else echo "未啟用（目前 ${cc:-?}）"; fi
}

bbr_on() {
	require_root || return 1
	if ! sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | grep -qw bbr; then
		modprobe tcp_bbr 2>/dev/null
		if ! sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | grep -qw bbr; then
			err "目前核心不支援 BBR（需要 4.9 以上且含 tcp_bbr 模組）。"
			return 1
		fi
	fi
	mkdir -p /etc/sysctl.d
	cat > "$SYSCTL_BBR" <<-'EOF'
	# butool：BBR 壅塞控制
	net.core.default_qdisc = fq
	net.ipv4.tcp_congestion_control = bbr
	EOF
	sysctl -e -p "$SYSCTL_BBR" >/dev/null 2>&1
	log_action "啟用 BBR"
	ok "BBR 已啟用：$(sysctl -n net.ipv4.tcp_congestion_control) / $(sysctl -n net.core.default_qdisc)"
}

bbr_off() {
	require_root || return 1
	rm -f "$SYSCTL_BBR"
	sysctl -w net.ipv4.tcp_congestion_control=cubic >/dev/null
	sysctl -w net.core.default_qdisc=fq_codel >/dev/null 2>&1
	log_action "停用 BBR"
	ok "已改回 cubic"
}

swap_set() {   # swap_set 大小MB
	require_root || return 1
	local size=$1
	[[ "$size" =~ ^[0-9]+$ ]] && (( size >= 128 )) || { err "大小至少 128 MB"; return 1; }
	local free_mb; free_mb=$(df -P -m / | awk 'NR==2{print $4}')
	(( size + 1024 > free_mb )) && { err "根目錄剩餘空間不足（剩 ${free_mb} MB）"; return 1; }

	if grep -q "^$SWAPFILE " /proc/swaps; then
		info "停用現有的 $SWAPFILE…"
		swapoff "$SWAPFILE" || { err "無法停用，可能記憶體不足以收回 swap 內容。"; return 1; }
	fi
	rm -f "$SWAPFILE"
	info "建立 ${size} MB 虛擬記憶體…"
	local fstype; fstype=$(stat -f -c %T / 2>/dev/null)
	if [ "$fstype" = "btrfs" ]; then
		truncate -s 0 "$SWAPFILE"; chattr +C "$SWAPFILE" 2>/dev/null
		dd if=/dev/zero of="$SWAPFILE" bs=1M count="$size" status=none
	elif ! fallocate -l "${size}M" "$SWAPFILE" 2>/dev/null; then
		dd if=/dev/zero of="$SWAPFILE" bs=1M count="$size" status=none
	fi
	chmod 600 "$SWAPFILE"
	mkswap "$SWAPFILE" >/dev/null && swapon "$SWAPFILE" || { err "啟用失敗"; rm -f "$SWAPFILE"; return 1; }
	grep -q "^$SWAPFILE " /etc/fstab || echo "$SWAPFILE none swap sw 0 0" >> /etc/fstab
	log_action "設定虛擬記憶體 ${size}MB"
	ok "虛擬記憶體已設定為 ${size} MB，重開機後仍有效"
}

swap_remove() {
	require_root || return 1
	grep -q "^$SWAPFILE " /proc/swaps && swapoff "$SWAPFILE"
	rm -f "$SWAPFILE"
	sed -i "\|^$SWAPFILE |d" /etc/fstab
	log_action "移除虛擬記憶體"
	ok "已移除 $SWAPFILE"
}

suggest_swap_mb() {
	local mt; mt=$(awk '/^MemTotal:/{print int($2/1024)}' /proc/meminfo)
	if   (( mt < 2048 )); then echo 2048
	elif (( mt < 8192 )); then echo "$mt"
	else echo 4096; fi
}

menu_swap() {
	title "虛擬記憶體（Swap）"
	echo -e "  ${D}目前：${N}"
	if [ "$(wc -l < /proc/swaps)" -gt 1 ]; then
		awk 'NR>1{printf "   %-24s %-10s %d MB（已用 %d MB）\n", $1, $2, $3/1024, $4/1024}' /proc/swaps
	else
		echo "   未啟用"
	fi
	if awk 'NR>1 && $1!="'"$SWAPFILE"'"' /proc/swaps | grep -q .; then
		warn "系統另有其他 swap（分割區），本工具只管理 $SWAPFILE。"
	fi
	echo
	echo -e "   ${C}1${N}  設定大小　${D}建議 $(suggest_swap_mb) MB${N}"
	echo -e "   ${C}2${N}  移除 $SWAPFILE"
	echo -e "   ${C}0${N}  返回"
	echo
	read -r -p "請選擇：" c
	case $c in
		1) local s; read -r -p "大小（MB）[$(suggest_swap_mb)]：" s; swap_set "${s:-$(suggest_swap_mb)}"; pause ;;
		2) confirm "確定移除？" && swap_remove; pause ;;
	esac
}

write_tune() {   # write_tune 模式名稱
	require_root || return 1
	local mode=$1
	mkdir -p /etc/sysctl.d
	{
		echo "# 調校模式: $mode"
		echo "# 由 butool 產生於 $(date '+%F %T')，要還原請刪除此檔後重新開機"
		echo
		echo "fs.file-max = 1048576"
		echo "net.ipv4.tcp_syncookies = 1"
		echo "net.ipv4.tcp_mtu_probing = 1"
		echo "net.ipv4.tcp_keepalive_time = 600"
		echo "net.ipv4.tcp_keepalive_intvl = 30"
		echo "net.ipv4.tcp_keepalive_probes = 5"
		case $mode in
			均衡)
				cat <<-'EOF'
				vm.swappiness = 10
				vm.vfs_cache_pressure = 50
				net.core.somaxconn = 4096
				net.core.netdev_max_backlog = 8192
				net.ipv4.tcp_max_syn_backlog = 8192
				net.ipv4.tcp_fin_timeout = 30
				net.ipv4.ip_local_port_range = 10240 65000
				EOF
				;;
			網站高流量)
				cat <<-'EOF'
				vm.swappiness = 10
				vm.vfs_cache_pressure = 50
				net.core.somaxconn = 65535
				net.core.netdev_max_backlog = 32768
				net.ipv4.tcp_max_syn_backlog = 65535
				net.ipv4.tcp_fin_timeout = 15
				net.ipv4.tcp_tw_reuse = 1
				net.ipv4.tcp_max_tw_buckets = 262144
				net.ipv4.tcp_slow_start_after_idle = 0
				net.ipv4.ip_local_port_range = 1024 65535
				net.core.rmem_max = 16777216
				net.core.wmem_max = 16777216
				net.ipv4.tcp_rmem = 4096 87380 16777216
				net.ipv4.tcp_wmem = 4096 65536 16777216
				net.netfilter.nf_conntrack_max = 262144
				EOF
				;;
			小型主機)
				cat <<-'EOF'
				vm.swappiness = 30
				vm.vfs_cache_pressure = 100
				net.core.somaxconn = 1024
				net.core.netdev_max_backlog = 2048
				net.ipv4.tcp_max_syn_backlog = 2048
				net.ipv4.tcp_fin_timeout = 30
				EOF
				;;
		esac
	} > "$SYSCTL_TUNE"
	sysctl -e -p "$SYSCTL_TUNE" >/dev/null 2>&1
	log_action "核心參數調校：$mode"
	ok "已套用「$mode」模式（設定檔：$SYSCTL_TUNE）"
}

menu_tune() {
	title "核心參數調校" "目前模式：$(tune_mode)"
	echo -e "   ${C}1${N}  均衡        ${D}一般用途伺服器，最保守${N}"
	echo -e "   ${C}2${N}  網站高流量  ${D}Web／反向代理／CDN 來源站，連線佇列與緩衝區加大${N}"
	echo -e "   ${C}3${N}  小型主機    ${D}1–2 GB 記憶體的小 VPS${N}"
	echo -e "   ${C}4${N}  還原        ${D}刪除調校設定（重開機後完全回到預設值）${N}"
	echo -e "   ${C}5${N}  查看目前設定檔內容"
	echo -e "   ${C}0${N}  返回"
	echo
	warn "正式環境建議先在一台測試，觀察沒問題再套用到其他主機。"
	read -r -p "請選擇：" c
	case $c in
		1) write_tune 均衡; pause ;;
		2) write_tune 網站高流量; pause ;;
		3) write_tune 小型主機; pause ;;
		4) require_root && confirm "確定還原？" && { rm -f "$SYSCTL_TUNE"; sysctl --system >/dev/null 2>&1; log_action "還原核心參數"; ok "已刪除設定檔，重開機後完全回到預設值"; }; pause ;;
		5) if [ -f "$SYSCTL_TUNE" ]; then cat "$SYSCTL_TUNE"; else info "尚未調校"; fi; pause ;;
	esac
}

limits_status() {
	if [ -f "$LIMITS_FILE" ]; then echo "已調高（1048576）"; else echo "系統預設（目前工作階段 $(ulimit -n)）"; fi
}

limits_on() {
	require_root || return 1
	cat > "$LIMITS_FILE" <<-'EOF'
	# butool：提高檔案開啟數上限
	*    soft nofile 1048576
	*    hard nofile 1048576
	root soft nofile 1048576
	root hard nofile 1048576
	EOF
	if has systemctl; then
		mkdir -p "$(dirname "$SYSTEMD_LIMITS")"
		printf '[Manager]\nDefaultLimitNOFILE=1048576\n' > "$SYSTEMD_LIMITS"
		systemctl daemon-reexec 2>/dev/null
	fi
	log_action "調高檔案開啟數上限"
	ok "已調高。新登入的工作階段與重新啟動的服務才會生效。"
}

limits_off() {
	require_root || return 1
	rm -f "$LIMITS_FILE" "$SYSTEMD_LIMITS"
	has systemctl && systemctl daemon-reexec 2>/dev/null
	log_action "還原檔案開啟數上限"
	ok "已還原為系統預設"
}

ntp_status() {
	if has timedatectl; then
		local s; s=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)
		[ "$s" = "yes" ] && echo "已同步" || echo "未同步"
	else
		echo "未知"
	fi
}

ntp_on() {
	require_root || return 1
	if has chronyc; then
		systemctl enable --now chronyd 2>/dev/null || systemctl enable --now chrony 2>/dev/null
		chronyc -a makestep >/dev/null 2>&1
	else
		timedatectl set-ntp true 2>/dev/null || { pkg_install chrony && systemctl enable --now chronyd 2>/dev/null || systemctl enable --now chrony; }
	fi
	sleep 2
	log_action "啟用時間同步"
	ok "時間同步狀態：$(ntp_status)"
	timedatectl 2>/dev/null | sed 's/^/   /'
}

quick_tune() {
	require_root || return 1
	title "一鍵建議調校"
	echo "  將套用以下設定："
	echo "   • 啟用 BBR"
	echo "   • 核心參數「均衡」模式"
	echo "   • 調高檔案開啟數上限"
	echo "   • 啟用時間同步"
	if [ "$(wc -l < /proc/swaps)" -le 1 ]; then
		echo "   • 建立 $(suggest_swap_mb) MB 虛擬記憶體（目前沒有 swap）"
	fi
	echo
	confirm "確定套用？" || return
	echo
	bbr_on; write_tune 均衡; limits_on; ntp_on >/dev/null && ok "時間同步：$(ntp_status)"
	[ "$(wc -l < /proc/swaps)" -le 1 ] && swap_set "$(suggest_swap_mb)"
}

menu_perf() {
	while true; do
		title "效能調校"
		kv "BBR" "$(bbr_status)"
		kv "核心參數" "$(tune_mode)"
		kv "虛擬記憶體" "$(awk '/^SwapTotal:/{ if ($2>0) printf "%d MB", $2/1024; else print "未啟用"}' /proc/meminfo)"
		kv "檔案開啟上限" "$(limits_status)"
		kv "時間同步" "$(ntp_status)"
		line
		echo -e "   ${C}1${N}  BBR 網路加速（開／關）"
		echo -e "   ${C}2${N}  虛擬記憶體（Swap）"
		echo -e "   ${C}3${N}  核心參數調校"
		echo -e "   ${C}4${N}  檔案開啟數上限（開／關）"
		echo -e "   ${C}5${N}  啟用時間同步"
		echo -e "   ${C}9${N}  ${Y}一鍵建議調校${N}"
		line
		echo -e "   ${C}0${N}  返回"
		echo
		read -r -p "請選擇：" c
		case $c in
			1) if [ "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)" = "bbr" ]; then
					confirm "BBR 已啟用，要關閉嗎？" && bbr_off
				else
					bbr_on
				fi; pause ;;
			2) menu_swap ;;
			3) menu_tune ;;
			4) if [ -f "$LIMITS_FILE" ]; then confirm "要還原為系統預設嗎？" && limits_off; else limits_on; fi; pause ;;
			5) ntp_on; pause ;;
			9) quick_tune; pause ;;
			0|q) return ;;
		esac
	done
}

# ==============================================================
#  6. 系統設定
# ==============================================================
set_timezone() {
	require_root || return 1
	title "設定時區" "目前：$(timedatectl show -p Timezone --value 2>/dev/null || date +%Z)"
	echo -e "   ${C}1${N}  Asia/Taipei（台北）"
	echo -e "   ${C}2${N}  UTC"
	echo -e "   ${C}3${N}  Asia/Tokyo（東京）"
	echo -e "   ${C}4${N}  Asia/Singapore（新加坡）"
	echo -e "   ${C}5${N}  自行輸入"
	echo -e "   ${C}0${N}  返回"
	read -r -p "請選擇：" c
	local tz
	case $c in
		1) tz=Asia/Taipei ;; 2) tz=UTC ;; 3) tz=Asia/Tokyo ;; 4) tz=Asia/Singapore ;;
		5) read -r -p "時區名稱（例如 America/Los_Angeles）：" tz ;;
		*) return ;;
	esac
	[ -f "/usr/share/zoneinfo/$tz" ] || { err "找不到時區 $tz"; return 1; }
	if has timedatectl; then timedatectl set-timezone "$tz"; else ln -sf "/usr/share/zoneinfo/$tz" /etc/localtime; fi
	log_action "時區改為 $tz"
	ok "時區已設為 $tz，目前時間 $(date '+%F %T')"
}

set_hostname() {
	require_root || return 1
	local old new; old=$(hostname)
	echo "目前主機名稱：$old"
	read -r -p "新的主機名稱（英數字與 -）：" new
	[[ "$new" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || { err "格式不正確"; return 1; }
	if has hostnamectl; then hostnamectl set-hostname "$new"; else echo "$new" > /etc/hostname; hostname "$new"; fi
	if grep -q '^127\.0\.1\.1' /etc/hosts; then
		sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$new/" /etc/hosts
	else
		echo -e "127.0.1.1\t$new" >> /etc/hosts
	fi
	log_action "主機名稱 $old → $new"
	ok "主機名稱已改為 $new（重新登入後提示字元才會更新）"
}

set_dns() {
	require_root || return 1
	title "設定 DNS" "目前：$(awk '/^nameserver/{printf "%s ", $2}' /etc/resolv.conf)"
	echo -e "   ${C}1${N}  Cloudflare   1.1.1.1 / 1.0.0.1"
	echo -e "   ${C}2${N}  Google       8.8.8.8 / 8.8.4.4"
	echo -e "   ${C}3${N}  Quad9        9.9.9.9 / 149.112.112.112"
	echo -e "   ${C}4${N}  中華電信     168.95.1.1 / 168.95.192.1"
	echo -e "   ${C}5${N}  自行輸入"
	echo -e "   ${C}0${N}  返回"
	read -r -p "請選擇：" c
	local d1 d2
	case $c in
		1) d1=1.1.1.1; d2=1.0.0.1 ;;
		2) d1=8.8.8.8; d2=8.8.4.4 ;;
		3) d1=9.9.9.9; d2=149.112.112.112 ;;
		4) d1=168.95.1.1; d2=168.95.192.1 ;;
		5) read -r -p "主要 DNS：" d1; read -r -p "次要 DNS（可留空）：" d2 ;;
		*) return ;;
	esac
	[ -n "$d1" ] || return 1

	if [ -L /etc/resolv.conf ] && readlink /etc/resolv.conf | grep -q systemd/resolve; then
		mkdir -p /etc/systemd/resolved.conf.d
		printf '[Resolve]\nDNS=%s %s\n' "$d1" "$d2" > /etc/systemd/resolved.conf.d/90-butool.conf
		systemctl restart systemd-resolved
		ok "已透過 systemd-resolved 設定 DNS：$d1 $d2"
	elif has nmcli && systemctl is-active NetworkManager >/dev/null 2>&1; then
		local con; con=$(nmcli -t -f NAME,DEVICE connection show --active | grep -v ':lo$' | head -n1 | cut -d: -f1)
		nmcli connection modify "$con" ipv4.ignore-auto-dns yes ipv4.dns "$d1 $d2"
		nmcli connection up "$con" >/dev/null
		ok "已透過 NetworkManager（連線 $con）設定 DNS：$d1 $d2"
	else
		cp -a /etc/resolv.conf "/etc/resolv.conf.bak.$(date +%Y%m%d%H%M%S)"
		{ echo "nameserver $d1"; [ -n "$d2" ] && echo "nameserver $d2"; } > /etc/resolv.conf
		ok "已寫入 /etc/resolv.conf（原檔已備份）"
	fi
	log_action "DNS 改為 $d1 $d2"
}

firewall_allow() {   # firewall_allow 連接埠
	if has ufw && ufw status 2>/dev/null | grep -q "Status: active"; then
		ufw allow "$1/tcp" >/dev/null && ok "ufw 已開放 $1/tcp"
	fi
	if has firewall-cmd && systemctl is-active firewalld >/dev/null 2>&1; then
		firewall-cmd --permanent --add-port="$1/tcp" >/dev/null && firewall-cmd --reload >/dev/null \
			&& ok "firewalld 已開放 $1/tcp"
	fi
}

set_ssh_port() {
	require_root || return 1
	local cur; cur=$(sshd -T 2>/dev/null | awk '/^port /{print $2; exit}')
	title "修改 SSH 連接埠" "目前：${cur:-22}"
	warn "雲端主機請先在雲端主控台的安全群組／防火牆開放新的連接埠！"
	local p
	read -r -p "新的連接埠（1024–65535）：" p
	[[ "$p" =~ ^[0-9]+$ ]] && (( p >= 1024 && p <= 65535 )) || { err "請輸入 1024–65535"; return 1; }
	if ss -tln | awk '{print $4}' | grep -qE "[:.]$p\$"; then err "連接埠 $p 已被占用"; return 1; fi
	confirm "確定把 SSH 改到 $p？" || return

	local bak="/etc/ssh/sshd_config.bak.$(date +%Y%m%d%H%M%S)"
	cp -a /etc/ssh/sshd_config "$bak"
	sed -i -E 's/^[[:space:]]*Port[[:space:]]/#&/' /etc/ssh/sshd_config
	for f in /etc/ssh/sshd_config.d/*.conf; do
		[ -f "$f" ] && sed -i -E 's/^[[:space:]]*Port[[:space:]]/#&/' "$f"
	done
	sed -i "1i Port $p" /etc/ssh/sshd_config

	if has getenforce && [ "$(getenforce)" = "Enforcing" ]; then
		if has semanage; then
			semanage port -a -t ssh_port_t -p tcp "$p" 2>/dev/null || semanage port -m -t ssh_port_t -p tcp "$p"
		else
			warn "SELinux 已啟用但缺少 semanage，請安裝 policycoreutils-python-utils 後再試。"
			cp -a "$bak" /etc/ssh/sshd_config; return 1
		fi
	fi

	if ! sshd -t 2>/dev/null; then
		err "設定檢查失敗，已還原原本設定。"
		cp -a "$bak" /etc/ssh/sshd_config; return 1
	fi
	firewall_allow "$p"

	if systemctl is-active ssh.socket >/dev/null 2>&1; then
		systemctl daemon-reload; systemctl restart ssh.socket
	else
		systemctl restart sshd 2>/dev/null || systemctl restart ssh
	fi
	log_action "SSH 連接埠 ${cur:-22} → $p"
	ok "SSH 已改為 $p（備份：$bak）"
	echo
	warn "請「保持目前這個視窗不要關」，另開一個視窗測試：ssh -p $p 使用者@主機"
	warn "確認能登入後，再到防火牆關閉舊的連接埠 ${cur:-22}。"
}

change_password() {
	require_root || return 1
	local u
	read -r -p "要改哪個帳號的密碼？[${SUDO_USER:-root}] " u
	u=${u:-${SUDO_USER:-root}}
	id "$u" >/dev/null 2>&1 || { err "找不到帳號 $u"; return 1; }
	passwd "$u" && log_action "變更 $u 的密碼"
}

menu_settings() {
	while true; do
		title "系統設定"
		kv "主機名稱" "$(hostname)"
		kv "時區" "$(timedatectl show -p Timezone --value 2>/dev/null || date +%Z)"
		kv "DNS" "$(awk '/^nameserver/{printf "%s ", $2}' /etc/resolv.conf)"
		kv "SSH 連接埠" "$(sshd -T 2>/dev/null | awk '/^port /{print $2; exit}')"
		line
		echo -e "   ${C}1${N}  設定時區"
		echo -e "   ${C}2${N}  修改主機名稱"
		echo -e "   ${C}3${N}  設定 DNS"
		echo -e "   ${C}4${N}  修改 SSH 連接埠"
		echo -e "   ${C}5${N}  變更帳號密碼"
		line
		echo -e "   ${C}0${N}  返回"
		echo
		read -r -p "請選擇：" c
		case $c in
			1) set_timezone; pause ;;
			2) set_hostname; pause ;;
			3) set_dns; pause ;;
			4) set_ssh_port; pause ;;
			5) change_password; pause ;;
			0|q) return ;;
		esac
	done
}

# ==============================================================
#  7. 監控與診斷
# ==============================================================
top_procs() {
	echo -e "${M}▍CPU 使用前 10 名${N}"
	ps -eo pid,user,%cpu,%mem,etime,comm --sort=-%cpu | head -n 11
	echo
	echo -e "${M}▍記憶體使用前 10 名${N}"
	ps -eo pid,user,%cpu,%mem,rss,comm --sort=-%mem | head -n 11 \
		| awk 'NR==1{print; next}{ $5=sprintf("%.0fMB",$5/1024); print }' | cols
}

conn_stats() {
	echo -e "${M}▍連線狀態統計${N}"
	ss -tan | awk 'NR>1{s[$1]++} END{for(k in s) printf "   %-12s %d\n", k, s[k]}' | sort -k2 -nr
	echo
	echo -e "${M}▍已建立連線來源 IP 前 15 名${N}"
	ss -tn state established 2>/dev/null | awk 'NR>1{print $4}' \
		| sed -E 's/^\[?([^]]*)\]?:[0-9]+$/\1/; s/^::ffff://' \
		| sort | uniq -c | sort -nr | head -n 15 | awk '{printf "   %6d  %s\n", $1, $2}'
}

disk_usage() {
	echo -e "${M}▍各分割區用量${N}"
	df -hT -x tmpfs -x devtmpfs -x overlay -x squashfs -x efivarfs 2>/dev/null
	echo
	local p
	read -r -p "要分析哪個目錄？[/] " p
	p=${p:-/}
	[ -d "$p" ] || { err "目錄不存在"; return; }
	info "計算中，目錄大時會比較久…"
	du -xh --max-depth=1 "$p" 2>/dev/null | sort -rh | head -n 15
}

big_files() {
	local s
	read -r -p "列出大於多少 MB 的檔案？[500] " s
	s=${s:-500}
	info "搜尋中（只搜尋根目錄所在分割區）…"
	find / -xdev -type f -size +"${s}"M -printf '%s\t%p\n' 2>/dev/null | sort -nr | head -n 20 \
		| awk -F'\t' '{printf "   %8.1f MB  %s\n", $1/1048576, $2}'
}

login_report() {
	echo -e "${M}▍最近成功登入${N}"
	if has last; then last -n 15 -a 2>/dev/null | head -n 15; else journalctl -u ssh -u sshd --no-pager 2>/dev/null | grep -i 'Accepted' | tail -n 15; fi
	echo
	echo -e "${M}▍SSH 登入失敗來源 前 15 名（近 7 天）${N}"
	local src
	if has journalctl; then
		src=$(journalctl -u ssh -u sshd --since "7 days ago" --no-pager 2>/dev/null)
	fi
	[ -z "$src" ] && src=$(cat /var/log/auth.log /var/log/secure 2>/dev/null)
	echo "$src" | grep -E 'Failed password|Invalid user' \
		| grep -oE 'from [0-9a-fA-F:.]+' | awk '{print $2}' \
		| sort | uniq -c | sort -nr | head -n 15 | awk '{printf "   %6d 次  %s\n", $1, $2}'
	echo
	info "如果失敗次數很多，建議改 SSH 連接埠、關閉密碼登入，或安裝 fail2ban。"
}

net_test() {
	echo -e "${M}▍連線測試${N}"
	local h
	for h in 1.1.1.1 8.8.8.8 168.95.1.1; do
		local r; r=$(ping -c 3 -W 2 "$h" 2>/dev/null | awk -F'/' '/^rtt|^round-trip/{printf "%.1f ms", $5}')
		printf "   %-14s %s\n" "$h" "${r:-${R}無回應${N}}"
	done
	echo
	echo -e "${M}▍DNS 解析測試${N}"
	for h in www.google.com www.akamai.com; do
		local ip; ip=$(getent hosts "$h" | awk '{print $1; exit}')
		printf "   %-18s %s\n" "$h" "${ip:-${R}解析失敗${N}}"
	done
}

menu_monitor() {
	while true; do
		title "監控與診斷"
		echo -e "   ${C}1${N}  即時資源監看       ${D}htop／top，按 q 離開${N}"
		echo -e "   ${C}2${N}  程序排行           ${D}最吃 CPU／記憶體的程式${N}"
		echo -e "   ${C}3${N}  監聽中的連接埠"
		echo -e "   ${C}4${N}  連線統計與來源 IP"
		echo -e "   ${C}5${N}  磁碟用量分析"
		echo -e "   ${C}6${N}  找出大型檔案"
		echo -e "   ${C}7${N}  異常的服務"
		echo -e "   ${C}8${N}  本次開機的錯誤日誌"
		echo -e "   ${C}9${N}  登入紀錄與 SSH 失敗嘗試"
		echo -e "   ${C}10${N} 網路連線與 DNS 測試"
		line
		echo -e "   ${C}0${N}  返回"
		echo
		read -r -p "請選擇：" c
		case $c in
			1) if has htop; then htop; elif has btop; then btop; else top; fi ;;
			2) clear; top_procs; pause ;;
			3) clear; echo -e "${M}▍監聽中的連接埠${N}"; ss -tulpn 2>/dev/null | awk 'NR==1 || /LISTEN|UNCONN/' | cols; pause ;;
			4) clear; conn_stats; pause ;;
			5) clear; disk_usage; pause ;;
			6) clear; big_files; pause ;;
			7) clear; systemctl --failed --no-pager 2>/dev/null || warn "此系統沒有 systemd"; pause ;;
			8) clear; journalctl -p err -b --no-pager -n 60 2>/dev/null || tail -n 60 /var/log/messages 2>/dev/null; pause ;;
			9) clear; login_report; pause ;;
			10) clear; net_test; pause ;;
			0|q) return ;;
		esac
	done
}

# ==============================================================
#  8. 排程管理
# ==============================================================
cron_add() {   # cron_add "時間表達式" "指令" "說明"
	( crontab -l 2>/dev/null | grep -vF "$3 $CRON_TAG"; echo "$1 $2 $3 $CRON_TAG" ) | crontab -
}

menu_cron() {
	require_root || { pause; return; }
	if ! has crontab; then
		warn "未安裝 cron。"
		if confirm "現在安裝？" Y; then
			case $PM in
				apt) pkg_install cron ;;
				dnf|yum) pkg_install cronie ;;
				*) pkg_install cronie ;;
			esac
			systemctl enable --now cron 2>/dev/null || systemctl enable --now crond 2>/dev/null
		else
			return
		fi
	fi
	while true; do
		title "排程管理（root 的 crontab）"
		crontab -l 2>/dev/null | grep -v '^#' | grep . | sed 's/^/   /' || true
		[ -z "$(crontab -l 2>/dev/null | grep -v '^#' | grep .)" ] && echo "   （沒有排程）"
		line
		echo -e "   ${C}1${N}  編輯排程           ${D}開啟編輯器${N}"
		echo -e "   ${C}2${N}  每週日 04:10 自動清理系統"
		echo -e "   ${C}3${N}  每小時記錄健康狀態  ${D}寫入 /var/log/butool-health.log${N}"
		echo -e "   ${C}4${N}  移除本工具建立的排程"
		line
		echo -e "   ${C}0${N}  返回"
		echo
		read -r -p "請選擇：" c
		case $c in
			1) EDITOR=${EDITOR:-$(command -v nano || command -v vi)} crontab -e ;;
			2) cron_add "10 4 * * 0" "$INSTALL_PATH clean -y >/dev/null 2>&1" "#weekly-clean"
			   ok "已新增"; log_action "新增排程：每週清理"; pause ;;
			3) cron_add "0 * * * *" "NO_COLOR=1 $INSTALL_PATH health | sed \"s/^/\$(date +\\\\%F\\\\ \\\\%R) /\" >> /var/log/butool-health.log" "#hourly-health"
			   ok "已新增，之後可用：tail /var/log/butool-health.log"; log_action "新增排程：每小時健康紀錄"; pause ;;
			4) crontab -l 2>/dev/null | grep -vF "$CRON_TAG" | crontab -
			   ok "已移除"; log_action "移除本工具排程"; pause ;;
			0|q) return ;;
		esac
	done
}

# ==============================================================
#  9. 多台主機
# ==============================================================
FLEET_USER="${SUDO_USER:-$(id -un)}"
FLEET_HOME="$(getent passwd "$FLEET_USER" 2>/dev/null | cut -d: -f6)"
FLEET_HOME="${FLEET_HOME:-$HOME}"
HOSTS_FILE="$FLEET_HOME/.config/butool/hosts"
SSH_OPTS=(-o ConnectTimeout=6 -o ServerAliveInterval=15)
REMOTE_ROOT='if [ "$(id -u)" -eq 0 ]; then S=""; else S="sudo"; fi;'

# 以原始使用者身分執行（用他的 SSH 金鑰）
as_user() {
	if [ "$EUID" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
		sudo -u "$SUDO_USER" -H "$@"
	else
		"$@"
	fi
}

fleet_hosts() {
	[ -f "$HOSTS_FILE" ] || return 1
	sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e '/^[[:space:]]*$/d' "$HOSTS_FILE"
}

fleet_check() {
	if ! fleet_hosts >/dev/null || [ -z "$(fleet_hosts)" ]; then
		err "主機清單是空的：$HOSTS_FILE"
		info "先用「編輯主機清單」加入主機，或執行：$DEFAULT_SHORTCUT fleet edit"
		return 1
	fi
}

fleet_edit() {
	as_user mkdir -p "$(dirname "$HOSTS_FILE")"
	if [ ! -f "$HOSTS_FILE" ]; then
		as_user tee "$HOSTS_FILE" >/dev/null <<-'EOF'
		# butool 主機清單：一行一台，可用 SSH 別名或 使用者@主機
		# 建議先設定好 SSH 金鑰登入，不然每台都要輸入密碼
		#
		# web01
		# admin@192.168.1.21
		# deploy@web02.example.com
		EOF
	fi
	local ed=${EDITOR:-$(command -v nano || command -v vi)}
	as_user "$ed" "$HOSTS_FILE"
}

fleet_health() {
	fleet_check || return 1
	local tmp; tmp=$(mktemp -d)
	chmod 777 "$tmp"
	local i=0 h
	local -a hosts
	mapfile -t hosts < <(fleet_hosts)
	info "同時檢查 ${#hosts[@]} 台主機…"
	echo
	for h in "${hosts[@]}"; do
		i=$((i + 1))
		(
			out=$(as_user ssh -n "${SSH_OPTS[@]}" -o BatchMode=yes "$h" \
				"if [ -x $INSTALL_PATH ]; then $INSTALL_PATH health; else echo __NOTOOL__; fi" 2>&1)
			rc=$?
			if (( rc == 255 )); then
				echo -e "${R}● 無法連線${N}  ${BD}$h${N}  ${D}$(echo "$out" | tail -n1)${N}"
			elif [[ "$out" == *__NOTOOL__* ]]; then
				echo -e "${Y}● 未安裝${N}  ${BD}$h${N}  ${D}請先執行「部署／升級本工具」${N}"
			else
				echo "$out"
			fi
		) > "$tmp/$(printf '%04d' $i)" 2>&1 &
	done
	wait
	cat "$tmp"/*
	rm -rf "$tmp"
}

fleet_each() {   # fleet_each "遠端指令" [需要 tty: 1]
	fleet_check || return 1
	local cmd=$1 tty=$2 h
	local -a hosts; mapfile -t hosts < <(fleet_hosts)
	for h in "${hosts[@]}"; do
		echo
		echo -e "${C}━━━━ ${BD}$h${N}${C} ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${N}"
		if [ "$tty" = "1" ]; then
			as_user ssh -t "${SSH_OPTS[@]}" "$h" "$cmd" || warn "$h 執行有錯誤"
		else
			as_user ssh -n "${SSH_OPTS[@]}" "$h" "$cmd" || warn "$h 執行有錯誤"
		fi
	done
}

fleet_deploy() {
	fleet_check || return 1
	local h
	local -a hosts; mapfile -t hosts < <(fleet_hosts)
	for h in "${hosts[@]}"; do
		echo -e "${C}› $h${N}"
		if as_user scp -q "${SSH_OPTS[@]}" "$SELF" "$h:/tmp/butool.sh"; then
			local src; src=$(get_update_url)
			local setsrc=""; [ -n "$src" ] && setsrc="\$S $INSTALL_PATH source '$src' >/dev/null;"
			as_user ssh -t "${SSH_OPTS[@]}" "$h" "$REMOTE_ROOT \$S bash /tmp/butool.sh install -q && $setsrc rm -f /tmp/butool.sh" \
				&& ok "$h 完成" || err "$h 安裝失敗"
		else
			err "$h 無法連線或複製失敗"
		fi
	done
}

fleet_cli() {   # butool fleet <子指令>
	local sub=$1; shift
	case $sub in
		edit) fleet_edit ;;
		list) fleet_check && fleet_hosts ;;
		health|"") fleet_health ;;
		info) fleet_each "$INSTALL_PATH info" 1 ;;
		update) fleet_each "$REMOTE_ROOT \$S $INSTALL_PATH update -y" 1 ;;
		clean) fleet_each "$REMOTE_ROOT \$S $INSTALL_PATH clean -y" 1 ;;
		deploy) fleet_deploy ;;
		self-update|upgrade) fleet_each "$REMOTE_ROOT \$S $INSTALL_PATH self-update -y" 1 ;;
		version) fleet_each "$INSTALL_PATH version" 0 ;;
		run) [ -n "$*" ] || { err "用法：$DEFAULT_SHORTCUT fleet run \"指令\""; return 1; }
			 fleet_each "$*" 1 ;;
		*) err "未知的子指令：$sub"; usage; return 1 ;;
	esac
}

menu_fleet() {
	while true; do
		local n=0
		[ -f "$HOSTS_FILE" ] && n=$(fleet_hosts | grep -c .)
		title "多台主機" "主機清單：$HOSTS_FILE（$n 台）　使用 $FLEET_USER 的 SSH 金鑰"
		echo -e "   ${C}1${N}  編輯主機清單"
		echo -e "   ${C}2${N}  ${G}全部健康檢查${N}      ${D}同時檢查，一台一行${N}"
		echo -e "   ${C}3${N}  全部系統總覽"
		echo -e "   ${C}4${N}  全部套件更新      ${D}逐台執行，需要時會詢問 sudo 密碼${N}"
		echo -e "   ${C}5${N}  全部系統清理"
		echo -e "   ${C}6${N}  全部線上更新本工具 ${D}各台從更新來源下載新版${N}"
		echo -e "   ${C}7${N}  部署本工具         ${D}把這台的 butool 直接複製過去（新主機用）${N}"
		echo -e "   ${C}8${N}  對全部主機執行指令"
		line
		echo -e "   ${C}0${N}  返回"
		echo
		read -r -p "請選擇：" c
		case $c in
			1) fleet_edit ;;
			2) clear; fleet_health; pause ;;
			3) fleet_cli info; pause ;;
			4) confirm "對 $n 台主機執行一般更新？" && fleet_cli update; pause ;;
			5) confirm "對 $n 台主機執行系統清理？" && fleet_cli clean; pause ;;
			6) confirm "讓 $n 台主機從更新來源更新本工具？" Y && fleet_cli self-update; pause ;;
			7) confirm "部署到 $n 台主機？" Y && fleet_deploy; pause ;;
			8) local cmd; read -r -p "要執行的指令：" cmd
			   [ -n "$cmd" ] && confirm "在 $n 台主機執行「$cmd」？" && fleet_each "$cmd" 1; pause ;;
			0|q) return ;;
		esac
	done
}

# ==============================================================
#  10. 本工具設定
# ==============================================================
# ---------- 線上更新 ----------
get_update_url() {
	local u=""
	[ -r "$UPDATE_URL_FILE" ] && u=$(head -n1 "$UPDATE_URL_FILE" | tr -d '[:space:]')
	echo "${u:-$UPDATE_URL}"
}

fetch() {   # fetch 網址 輸出檔
	local sep="?"; [[ "$1" == *\?* ]] && sep="&"
	local url="$1${sep}t=$(date +%s)"   # 避開 CDN／瀏覽器快取
	if has curl; then curl -fsSL --max-time 30 -o "$2" "$url"
	elif has wget; then wget -q -T 30 -O "$2" "$url"
	else err "需要 curl 或 wget"; return 1; fi
}

ver_gt() {   # ver_gt A B → A 比 B 新
	[ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$1" ]
}

file_version() { grep -m1 '^VERSION=' "$1" 2>/dev/null | cut -d'"' -f2; }

set_source() {
	require_root || return 1
	local u=$1
	if [ -z "$u" ]; then
		echo "目前更新來源：$(get_update_url || true)"
		read -r -p "新的網址（直接指向 butool.sh）：" u
	fi
	[ -z "$u" ] && return 1
	[[ "$u" =~ ^https?:// ]] || { err "網址要以 https:// 開頭"; return 1; }
	[[ "$u" =~ ^http:// ]] && warn "建議使用 https，避免檔案在傳輸中被竄改。"
	mkdir -p "$(dirname "$UPDATE_URL_FILE")"
	echo "$u" > "$UPDATE_URL_FILE"
	rm -f "$UPDATE_CACHE"
	log_action "設定更新來源 $u"
	ok "更新來源已設為 $u"
}

self_update() {   # self_update [-y] [--force]
	require_root || return 1
	local yes=0 force=0 a
	for a in "$@"; do case $a in -y) yes=1 ;; --force) force=1 ;; esac; done
	local url; url=$(get_update_url)
	if [ -z "$url" ]; then
		err "尚未設定更新來源。"
		info "請執行：sudo $DEFAULT_SHORTCUT source https://你的網址/butool.sh"
		return 1
	fi
	local tmp; tmp=$(mktemp)
	info "下載 $url"
	if ! fetch "$url" "$tmp"; then err "下載失敗"; rm -f "$tmp"; return 1; fi

	# 基本檢查：確定抓到的是本工具，而且語法正確
	if ! head -n1 "$tmp" | grep -q '^#!.*bash' || ! grep -q '^APP_NAME="小八工具箱"' "$tmp"; then
		err "下載的檔案不是小八工具箱（網址錯了，或抓到錯誤頁面）"; rm -f "$tmp"; return 1
	fi
	if ! bash -n "$tmp" 2>/dev/null; then
		err "下載的檔案語法有誤，已取消更新"; rm -f "$tmp"; return 1
	fi

	# 校驗碼（有放 .sha256 檔才檢查）
	local sumf; sumf=$(mktemp)
	if fetch "$url.sha256" "$sumf" 2>/dev/null && [ -s "$sumf" ]; then
		local want got
		want=$(awk '{print $1; exit}' "$sumf"); got=$(sha256sum "$tmp" | awk '{print $1}')
		if [ "$want" != "$got" ]; then
			err "SHA256 校驗不符，已取消更新"; rm -f "$tmp" "$sumf"; return 1
		fi
		ok "SHA256 校驗通過"
	else
		warn "更新來源沒有 .sha256 校驗檔，略過校驗"
	fi
	rm -f "$sumf"

	local newv; newv=$(file_version "$tmp")
	mkdir -p "$(dirname "$UPDATE_CACHE")"; echo "$newv" > "$UPDATE_CACHE"
	if (( force == 0 )); then
		if [ "$newv" = "$VERSION" ]; then ok "已經是最新版 v$VERSION"; rm -f "$tmp"; return 0; fi
		if ver_gt "$VERSION" "$newv"; then
			warn "更新來源的版本 v$newv 比目前 v$VERSION 舊，略過（要降版請加 --force）"
			rm -f "$tmp"; return 0
		fi
	fi
	(( yes == 1 )) || confirm "從 v$VERSION 更新到 v$newv？" Y || { rm -f "$tmp"; return 0; }

	# 先寫到暫存檔再改名，避免正在執行的程式讀到一半的檔案
	install -m 755 "$tmp" "$INSTALL_PATH.new" && mv -f "$INSTALL_PATH.new" "$INSTALL_PATH"
	rm -f "$tmp"
	log_action "線上更新 v$VERSION → v$newv"
	ok "$(hostname)：已更新到 v$newv"
	UPDATED=1
}

# 每天最多在背景查一次新版，不會拖慢選單
check_update_bg() {
	[ "$EUID" -eq 0 ] || return 0
	local url; url=$(get_update_url); [ -n "$url" ] || return 0
	if [ -z "$(find "$UPDATE_CACHE" -mmin -1440 2>/dev/null)" ]; then
		mkdir -p "$(dirname "$UPDATE_CACHE")"; touch "$UPDATE_CACHE"
		( t=$(mktemp); fetch "$url" "$t" 2>/dev/null && v=$(file_version "$t") && [ -n "$v" ] && echo "$v" > "$UPDATE_CACHE"; rm -f "$t" ) >/dev/null 2>&1 &
		disown 2>/dev/null
	fi
}

new_version_note() {
	local v; v=$(cat "$UPDATE_CACHE" 2>/dev/null)
	[ -n "$v" ] && ver_gt "$v" "$VERSION" && echo -e "  ${Y}★ 有新版本 v$v，請到「10 本工具設定」更新${N}"
}

# 從舊名稱 svtool 搬移設定（舊版叫「伺服器管家」）
migrate_svtool() {
	local old=/usr/local/bin/svtool moved=0 l f
	if [ -e "$old" ]; then
		for l in /usr/local/bin/*; do
			[ -L "$l" ] && [ "$(readlink -f "$l")" = "$old" ] && rm -f "$l"
		done
		rm -f "$old"; moved=1
	fi
	for f in sysctl.d/90-%s-tune.conf sysctl.d/91-%s-bbr.conf security/limits.d/90-%s.conf systemd/system.conf.d/90-%s.conf; do
		local from="/etc/$(printf "$f" svtool)" to="/etc/$(printf "$f" butool)"
		[ -f "$from" ] && { mv -f "$from" "$to"; moved=1; }
	done
	[ -f /var/log/svtool.log ] && { cat /var/log/svtool.log >> "$LOG_FILE"; rm -f /var/log/svtool.log; }
	if crontab -l 2>/dev/null | grep -q 'svtool'; then
		crontab -l 2>/dev/null | sed 's/svtool/butool/g' | crontab -; moved=1
	fi
	local hf="$FLEET_HOME/.config/svtool/hosts"
	if [ -f "$hf" ] && [ ! -f "$HOSTS_FILE" ]; then
		mkdir -p "$(dirname "$HOSTS_FILE")"; cp -a "$hf" "$HOSTS_FILE"
		chown -R "$FLEET_USER": "$(dirname "$HOSTS_FILE")" 2>/dev/null; moved=1
	fi
	(( moved == 1 )) && ok "已從舊版 svtool 搬移設定，並移除舊指令 sv"
	return 0
}

do_install() {   # do_install [捷徑名稱] [-q]
	require_root || return 1
	local name=${1:-$DEFAULT_SHORTCUT}
	if [ "$SELF" != "$INSTALL_PATH" ]; then
		install -m 755 "$SELF" "$INSTALL_PATH" || return 1
	fi
	local existing; existing=$(command -v "$name" 2>/dev/null)
	if [ -n "$existing" ] && [ "$(readlink -f "$existing")" != "$INSTALL_PATH" ]; then
		err "指令 $name 已被其他程式使用（$existing），請換一個名稱。"
		return 1
	fi
	ln -sf "$INSTALL_PATH" "/usr/local/bin/$name"
	migrate_svtool
	log_action "安裝 butool $VERSION，捷徑 $name"
	[ "$2" = "-q" ] || ok "安裝完成！之後輸入 ${BD}sudo $name${N} 即可開啟（版本 $VERSION）"
	[ "$2" = "-q" ] && ok "$(hostname)：butool $VERSION 已安裝"
	return 0
}

do_uninstall() {
	require_root || return 1
	local l
	for l in /usr/local/bin/*; do
		[ -L "$l" ] && [ "$(readlink -f "$l")" = "$INSTALL_PATH" ] && rm -f "$l"
	done
	rm -f "$INSTALL_PATH"
	crontab -l 2>/dev/null | grep -vF "$CRON_TAG" | crontab - 2>/dev/null
	ok "已移除 butool 與它建立的排程。"
	info "效能調校設定仍保留，如需還原請手動刪除："
	echo "   $SYSCTL_TUNE  $SYSCTL_BBR  $LIMITS_FILE  $SYSTEMD_LIMITS"
}

menu_self() {
	while true; do
		local inst="未安裝"; [ -x "$INSTALL_PATH" ] && inst="已安裝於 $INSTALL_PATH"
		local links; links=$(for l in /usr/local/bin/*; do [ -L "$l" ] && [ "$(readlink -f "$l")" = "$INSTALL_PATH" ] && basename "$l"; done | paste -sd' ' -)
		title "本工具設定" "版本 $VERSION　　$inst　　捷徑：${links:-無}"
		kv "新主機安裝" "$QUICK_CMD"
		kv "更新來源" "$(u=$(get_update_url); echo "${u:-${D}未設定${N}}")"
		new_version_note
		line
		echo -e "   ${C}1${N}  ${G}線上更新本工具${N}"
		echo -e "   ${C}2${N}  設定更新來源"
		echo -e "   ${C}3${N}  安裝到系統／新增捷徑指令"
		echo -e "   ${C}4${N}  查看操作紀錄       ${D}$LOG_FILE${N}"
		echo -e "   ${C}5${N}  移除本工具"
		echo -e "   ${C}0${N}  返回"
		echo
		read -r -p "請選擇：" c
		case $c in
			1) UPDATED=0; self_update
			   if [ "$UPDATED" = 1 ]; then pause; exec bash "$INSTALL_PATH"; fi; pause ;;
			2) set_source; pause ;;
			3) local n; read -r -p "捷徑指令名稱 [$DEFAULT_SHORTCUT]：" n; do_install "${n:-$DEFAULT_SHORTCUT}"; pause ;;
			4) if [ -f "$LOG_FILE" ]; then tail -n 40 "$LOG_FILE"; else info "還沒有紀錄"; fi; pause ;;
			5) confirm "確定移除本工具？" && { do_uninstall; pause; exit 0; }; pause ;;
			0|q) return ;;
		esac
	done
}

# ==============================================================
#  主選單
# ==============================================================
first_run_install() {
	[ -x "$INSTALL_PATH" ] && return 0
	clear 2>/dev/null
	hline
	echo -e "  ${BD}歡迎使用${APP_NAME}${N} ${D}v$VERSION${N}"
	hline
	echo
	echo -e "  簡單好用的 Linux 主機管理工具：系統資訊、更新維護、效能調校。"
	echo
	if confirm "要安裝到這台主機嗎？之後輸入 sudo $DEFAULT_SHORTCUT 就能開啟" Y; then
		do_install "$DEFAULT_SHORTCUT"
		sleep 1
	fi
}

main_menu() {
	MENU_MODE=1
	first_run_install
	check_update_bg
	while true; do
		read -r _ _ mp <<< "$(mem_stats)"
		read -r _ _ dp <<< "$(disk_root)"
		local load; load=$(awk '{print $1}' /proc/loadavg)
		clear 2>/dev/null
		hline
		echo -e "  ${BD}${APP_NAME}${N} ${D}v$VERSION${N}      ${BD}$(hostname)${N} ${D}· $(os_name)${N}"
		echo -e "  ${D}負載${N} $load   ${D}記憶體${N} $(bar "$mp" 10)   ${D}磁碟${N} $(bar "$dp" 10)"
		new_version_note
		hline
		echo -e "  ${M}查看${N}"
		echo -e "   ${C}1${N}  系統總覽            ${C}2${N}  健康檢查"
		echo -e "  ${M}維護${N}"
		echo -e "   ${C}3${N}  套件更新            ${C}4${N}  系統清理"
		echo -e "  ${M}調校與設定${N}"
		echo -e "   ${C}5${N}  效能調校            ${C}6${N}  系統設定"
		echo -e "  ${M}工具${N}"
		echo -e "   ${C}7${N}  監控與診斷          ${C}8${N}  排程管理"
		echo -e "   ${C}9${N}  多台主機            ${C}10${N} 本工具設定"
		line
		echo -e "   ${C}r${N}  重新開機            ${C}0${N}  離開"
		echo
		read -r -p "請選擇：" c
		case $c in
			1) show_info; pause ;;
			2) show_health; pause ;;
			3) menu_update ;;
			4) menu_clean ;;
			5) menu_perf ;;
			6) menu_settings ;;
			7) menu_monitor ;;
			8) menu_cron ;;
			9) menu_fleet ;;
			10) menu_self ;;
			r|R) if confirm "確定要立即重新開機？"; then log_action "重新開機"; reboot; fi ;;
			0|q|Q) clear; exit 0 ;;
		esac
	done
}

usage() {
	cat <<-EOF
	${APP_NAME} v$VERSION　　簡單好用的 Linux 主機管理工具

	安裝：$QUICK_CMD
	用法：sudo bu            開啟選單
	      bu [指令]          直接執行

	  info                 系統總覽
	  health               健康檢查（一行摘要）
	  update [-y]          一般更新
	  update full [-y]     完整更新
	  update security      只裝安全性更新
	  clean [-y] [天數]    系統清理（預設保留日誌 14 天）
	  bbr on|off           開關 BBR
	  swap <MB>|off        設定或移除虛擬記憶體
	  tune 均衡|網站高流量|小型主機|off
	  install [名稱]       安裝到系統並建立捷徑（預設 bu）
	  uninstall            移除本工具
	  self-update [-y]     從更新來源線上更新本工具
	  source <網址>        設定更新來源

	  fleet edit           編輯多台主機清單
	  fleet health         全部主機健康檢查
	  fleet info|update|clean
	  fleet self-update    全部主機從更新來源更新本工具
	  fleet version        查看全部主機的工具版本
	  fleet deploy         把這台的本工具直接複製到全部主機
	  fleet run "指令"     在全部主機執行指令

	  version / help
	EOF
}

# 需要 root 的指令自動改用 sudo
elevate() {
	if [ "$EUID" -ne 0 ]; then
		if has sudo; then exec sudo bash "$SELF" "$@"; fi
		err "需要管理員權限，請改用 root 執行。"; exit 1
	fi
}

# ==============================================================
#  進入點
# ==============================================================
case "$1" in
	"")
		[ -t 0 ] || { usage; exit 1; }
		elevate
		main_menu ;;
	info) show_info ;;
	health) health_line ;;
	update)
		elevate "$@"
		shift
		mode=normal; yes=0
		for a in "$@"; do
			case $a in
				full) mode=full ;; security) mode=security ;; -y) yes=1 ;;
			esac
		done
		if (( yes == 1 )) || confirm "執行 $mode 更新？" Y; then do_update "$mode"; fi ;;
	clean)
		elevate "$@"
		shift
		days=14; yes=0
		for a in "$@"; do
			case $a in -y) yes=1 ;; [0-9]*) days=$a ;; esac
		done
		if (( yes == 1 )) || confirm "執行系統清理（日誌保留 $days 天）？" Y; then do_clean "$days"; fi ;;
	bbr)
		elevate "$@"
		case $2 in on) bbr_on ;; off) bbr_off ;; *) echo "BBR：$(bbr_status)" ;; esac ;;
	swap)
		elevate "$@"
		case $2 in off) swap_remove ;; "") swap_set "$(suggest_swap_mb)" ;; *) swap_set "$2" ;; esac ;;
	tune)
		elevate "$@"
		case $2 in
			均衡|網站高流量|小型主機) write_tune "$2" ;;
			off) rm -f "$SYSCTL_TUNE"; sysctl --system >/dev/null 2>&1; ok "已刪除調校設定，重開機後回到預設值" ;;
			*) echo "目前模式：$(tune_mode)"; echo "可用：均衡｜網站高流量｜小型主機｜off" ;;
		esac ;;
	install)
		elevate "$@"
		shift
		name=$DEFAULT_SHORTCUT; quiet=""
		for a in "$@"; do
			case $a in -q) quiet="-q" ;; *) name=$a ;; esac
		done
		do_install "$name" "$quiet" ;;
	uninstall) elevate "$@"; confirm "確定移除本工具？" && do_uninstall ;;
	self-update|upgrade) elevate "$@"; shift; self_update "$@" ;;
	source) elevate "$@"; set_source "$2" ;;
	fleet) shift; fleet_cli "$@" ;;
	version|-v|--version) echo "butool $VERSION" ;;
	help|-h|--help) usage ;;
	*) err "未知的指令：$1"; echo; usage; exit 1 ;;
esac
