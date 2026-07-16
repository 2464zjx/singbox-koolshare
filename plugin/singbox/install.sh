#!/bin/sh

# Offline installer for the single tested target:
# RT-AX86U_PRO / Merlin 3006.102.7_2 / aarch64 / rogsoft 1.9.56.
# A fresh install is passive and disabled. No firewall, route or module is
# touched until the user explicitly enables the plugin in WebUI.

KSROOT="/koolshare"
MODULE="singbox"
TITLE="sing-box"
DESCRIPTION="sing-box IPv4 透明代理（RT-AX86U Pro 专版）"
DIR=$(CDPATH= cd "$(dirname "$0")" 2>/dev/null && pwd)
INSTALL_STAGE=
UPGRADE_QUIESCED=0
ENABLE_SUSPENDED=0
WAS_ENABLED=0
MANAGE_LOCK="/tmp/singbox-runtime/action.lock"
MANAGE_LOCK_HELD=0
CRU=
SCHEDULE_REMOVED=0
OLD_AUTO_UPDATE=0
OLD_UPDATE_HOUR=4

release_manage_lock() {
    [ "${MANAGE_LOCK_HELD}" = 1 ] || return 0
    MANAGE_OWNER=$(sed -n '1p' "${MANAGE_LOCK}/pid" 2>/dev/null)
    if [ "${MANAGE_OWNER}" = "$$" ]; then
        rm -f "${MANAGE_LOCK}/pid" 2>/dev/null
        rmdir "${MANAGE_LOCK}" 2>/dev/null
    fi
    MANAGE_LOCK_HELD=0
}

acquire_manage_lock() {
    mkdir -p /tmp/singbox-runtime || return 1
    chmod 700 /tmp/singbox-runtime 2>/dev/null
    if mkdir "${MANAGE_LOCK}" 2>/dev/null; then
        printf '%s\n' "$$" > "${MANAGE_LOCK}/pid" || {
            rm -f "${MANAGE_LOCK}/pid" 2>/dev/null
            rmdir "${MANAGE_LOCK}" 2>/dev/null
            return 1
        }
        MANAGE_LOCK_HELD=1
        return 0
    fi
    MANAGE_OWNER=$(sed -n '1p' "${MANAGE_LOCK}/pid" 2>/dev/null)
    case "${MANAGE_OWNER}" in
        ''|*[!0-9]*)
            # Another process may have created the directory and not yet
            # completed its PID write. Give that atomic handoff one second.
            sleep 1
            MANAGE_OWNER=$(sed -n '1p' "${MANAGE_LOCK}/pid" 2>/dev/null)
            case "${MANAGE_OWNER}" in ''|*[!0-9]*) MANAGE_OWNER= ;; esac
            ;;
    esac
    if [ -n "${MANAGE_OWNER}" ] && kill -0 "${MANAGE_OWNER}" 2>/dev/null; then
        return 1
    fi
    rm -f "${MANAGE_LOCK}/pid" 2>/dev/null
    rmdir "${MANAGE_LOCK}" 2>/dev/null || return 1
    mkdir "${MANAGE_LOCK}" 2>/dev/null || return 1
    printf '%s\n' "$$" > "${MANAGE_LOCK}/pid" || {
        rm -f "${MANAGE_LOCK}/pid" 2>/dev/null
        rmdir "${MANAGE_LOCK}" 2>/dev/null
        return 1
    }
    MANAGE_LOCK_HELD=1
}

restore_previous_schedule() {
    [ "${SCHEDULE_REMOVED}" = 1 ] || return 0
    [ "${OLD_AUTO_UPDATE}" = 1 ] || return 0
    [ -x "${CRU:-}" ] || return 0
    [ -x "${KSROOT}/scripts/singbox_subscribe.sh" ] || return 0
    case "${OLD_UPDATE_HOUR}" in
        ''|*[!0-9]*) OLD_UPDATE_HOUR=4 ;;
        *) [ "${OLD_UPDATE_HOUR}" -le 23 ] 2>/dev/null || OLD_UPDATE_HOUR=4 ;;
    esac
    "${CRU}" a singbox_update "0 ${OLD_UPDATE_HOUR} * * * ${KSROOT}/scripts/singbox_subscribe.sh cron" >/dev/null 2>&1 || true
}

fail_install() {
    printf '%s\n' "singbox: $1"
    if [ "${UPGRADE_QUIESCED}" = 1 ]; then
        dbus set singbox_enable=0 >/dev/null 2>&1
        dbus set singbox_runtime_status=install-error >/dev/null 2>&1
        dbus set "singbox_last_error=安装未完成，已保持直连，请重新安装完整离线包" >/dev/null 2>&1
    elif [ "${ENABLE_SUSPENDED}" = 1 ]; then
        dbus set "singbox_enable=${WAS_ENABLED:-0}" >/dev/null 2>&1
    fi
    restore_previous_schedule
    release_manage_lock
    [ -z "${INSTALL_STAGE}" ] || rm -rf "${INSTALL_STAGE}" >/dev/null 2>&1
    rm -rf "/tmp/${MODULE}" "/tmp/${MODULE}.tar.gz" >/dev/null 2>&1
    exit 1
}

interrupt_install() {
    trap - 1 2 15
    fail_install "安装过程被中断；已停止替换并保留安全状态。"
}

[ -n "${DIR}" ] || fail_install "无法确定安装包目录。"
[ -d "${KSROOT}" ] || fail_install "未检测到 Koolshare 软件中心。"
[ -f "${KSROOT}/scripts/base.sh" ] || fail_install "软件中心基础脚本缺失。"
[ -f /usr/bin/skipd ] || fail_install "未检测到 rogsoft 软件中心的 skipd。"
grep -q '^hnd$' "${DIR}/.valid" 2>/dev/null || fail_install "离线包平台标记无效。"

MODEL=$(nvram get productid 2>/dev/null)
ARCH=$(uname -m 2>/dev/null)
FIRMVER=$(nvram get firmver 2>/dev/null)
BUILDNO=$(nvram get buildno 2>/dev/null)
EXTENDNO=$(nvram get extendno 2>/dev/null)
KERNEL=$(uname -r 2>/dev/null)
[ "${MODEL}" = RT-AX86U_PRO ] || fail_install "首版仅支持 RT-AX86U_PRO，当前为 ${MODEL:-未知}。"
[ "${ARCH}" = aarch64 ] || fail_install "首版仅支持 aarch64 内核，当前为 ${ARCH:-未知}。"
[ "${FIRMVER}" = 3.0.0.6 ] && [ "${BUILDNO}" = 102.7 ] && [ "${EXTENDNO}" = 2 ] || \
    fail_install "首版仅支持 Merlin 3006.102.7_2，当前为 ${FIRMVER:-未知}/${BUILDNO:-未知}_${EXTENDNO:-未知}。"
[ "${KERNEL}" = 4.19.183 ] || fail_install "首版仅支持已核验内核 4.19.183，当前为 ${KERNEL:-未知}。"

READLINK=
for CANDIDATE in /usr/bin/readlink /bin/readlink /usr/sbin/readlink /sbin/readlink
do
    [ -x "${CANDIDATE}" ] && READLINK=${CANDIDATE} && break
done
[ -x "${READLINK}" ] || fail_install "缺少 readlink，无法核验安装路径。"
KS_REAL=$("${READLINK}" -f "${KSROOT}" 2>/dev/null)
[ "${KS_REAL}" = /jffs/.koolshare ] || fail_install "本包仅支持 /koolshare 指向 /jffs/.koolshare 的布局。"
JFFS_TYPE=$(awk '$2 == "/jffs" { print $3; exit }' /proc/mounts 2>/dev/null)
[ "${JFFS_TYPE}" = ext4 ] || fail_install "本包仅支持已核验的 /jffs ext4 布局，当前为 ${JFFS_TYPE:-未知}。"

. "${KSROOT}/scripts/base.sh"

SC_VERSION=$(dbus get softcenter_version 2>/dev/null)
[ "${SC_VERSION}" = 1.9.56 ] || fail_install "需要已核验的 Koolshare 软件中心 1.9.56，当前为 ${SC_VERSION:-未知}。"

[ -d /jffs ] && [ -w /jffs ] || fail_install "/jffs 未就绪或不可写。"
[ -x "${DIR}/bin/sing-box" ] || chmod 755 "${DIR}/bin/sing-box" 2>/dev/null
[ -x "${DIR}/bin/singbox-sub" ] || chmod 755 "${DIR}/bin/singbox-sub" 2>/dev/null
[ -x "${DIR}/bin/sing-box" ] || fail_install "离线包缺少 sing-box 核心。"
[ -x "${DIR}/bin/singbox-sub" ] || fail_install "离线包缺少订阅转换器。"

CORE_INFO=$("${DIR}/bin/sing-box" version 2>&1) || fail_install "ARM64 sing-box 核心无法在本机执行。"
printf '%s\n' "${CORE_INFO}" | grep -q '^sing-box version 1\.13\.14$' || fail_install "核心版本不是已验证的 1.13.14。"
"${DIR}/bin/singbox-sub" version 2>/dev/null | grep -q '^singbox-sub 0\.1\.1$' || fail_install "订阅转换器自检失败。"

for REQUIRED in \
    "${DIR}/scripts/singbox_base.sh" \
    "${DIR}/scripts/singbox_service.sh" \
    "${DIR}/scripts/singbox_generate.sh" \
    "${DIR}/scripts/singbox_subscribe.sh" \
    "${DIR}/scripts/singbox_config.sh" \
    "${DIR}/scripts/singbox_status.sh" \
    "${DIR}/scripts/singbox_hook.sh" \
    "${DIR}/init.d/S99singbox.sh" \
    "${DIR}/init.d/N99singbox.sh" \
    "${DIR}/init.d/M99singbox.sh" \
    "${DIR}/init.d/U99singbox.sh" \
    "${DIR}/webs/Module_singbox.asp" \
    "${DIR}/res/icon-singbox.png" \
    "${DIR}/rules/geosite-cn.srs" \
    "${DIR}/rules/geoip-cn.srs" \
    "${DIR}/rules/geoip-cn.txt" \
    "${DIR}/uninstall.sh" \
    "${DIR}/version"
do
    [ -f "${REQUIRED}" ] || fail_install "安装包文件不完整：${REQUIRED##*/}"
done

PLVER=$(sed -n '1p' "${DIR}/version" 2>/dev/null)
[ -n "${PLVER}" ] || fail_install "版本文件为空。"

# Take the global action lock before removing the scheduler. A cron job that
# entered first owns this lock and makes the upgrade stop without changing its
# schedule; a cron job that starts later observes our lock and skips.
acquire_manage_lock || fail_install "订阅或 WebUI 操作正在执行；本次安装安全中止，请稍后重试。"
trap 'interrupt_install' 1 2 15
WAS_ENABLED=$(dbus get singbox_enable 2>/dev/null)
[ "${WAS_ENABLED}" = 1 ] || WAS_ENABLED=0
OLD_AUTO_UPDATE=$(dbus get singbox_auto_update 2>/dev/null)
[ "${OLD_AUTO_UPDATE}" = 1 ] || OLD_AUTO_UPDATE=0
OLD_UPDATE_HOUR=$(dbus get singbox_update_hour 2>/dev/null)
for CANDIDATE in /usr/sbin/cru /sbin/cru /usr/bin/cru /bin/cru
do
    [ -x "${CANDIDATE}" ] && CRU=${CANDIDATE} && break
done
if [ -x "${CRU:-}" ]; then
    "${CRU}" d singbox_update >/dev/null 2>&1
    SCHEDULE_REMOVED=1
fi

# Upgrade safety: detach plugin rules before replacing an executing binary.
if [ -x "${KSROOT}/scripts/singbox_service.sh" ]; then
    ENABLE_SUSPENDED=1
    dbus set singbox_enable=0 >/dev/null 2>&1
    if ! "${KSROOT}/scripts/singbox_service.sh" stop upgrade >/dev/null 2>&1; then
        dbus set "singbox_enable=${WAS_ENABLED:-0}" >/dev/null 2>&1
        ENABLE_SUSPENDED=0
        fail_install "旧版本未能安全恢复直连，安装已中止且文件未替换。"
    fi
    UPGRADE_QUIESCED=1
fi

# The new backend performs a read-only namespace/process check even on a fresh
# install. Refuse replacement if an old core, owned chain or ownership marker
# remains; files have not been changed at this point.
if ! /bin/sh "${DIR}/scripts/singbox_service.sh" verify-clean >/dev/null 2>&1; then
    fail_install "无法确认旧核心和专用网络状态已完全清理；安装文件未替换。"
fi

printf '%s\n' "singbox: 正在安装 ${TITLE} ${PLVER}……"
mkdir -p "${KSROOT}/bin" "${KSROOT}/init.d" "${KSROOT}/scripts" \
    "${KSROOT}/webs" "${KSROOT}/res" "${KSROOT}/singbox/rules" \
    "${KSROOT}/singbox/licenses" "${KSROOT}/configs/singbox" /tmp/upload || \
    fail_install "创建安装目录失败。"

INSTALL_STAGE="${KSROOT}/singbox/.install.$$"
rm -rf "${INSTALL_STAGE}" >/dev/null 2>&1
mkdir -p "${INSTALL_STAGE}/bin" "${INSTALL_STAGE}/scripts" "${INSTALL_STAGE}/init.d" \
    "${INSTALL_STAGE}/webs" "${INSTALL_STAGE}/res" "${INSTALL_STAGE}/rules" \
    "${INSTALL_STAGE}/licenses" || fail_install "创建安装暂存目录失败。"

cp -f "${DIR}/bin/sing-box" "${INSTALL_STAGE}/bin/sing-box" || fail_install "暂存核心失败。"
cp -f "${DIR}/bin/singbox-sub" "${INSTALL_STAGE}/bin/singbox-sub" || fail_install "暂存订阅转换器失败。"
for NAME in singbox_base.sh singbox_service.sh singbox_generate.sh singbox_subscribe.sh singbox_config.sh singbox_status.sh singbox_hook.sh
do
    cp -f "${DIR}/scripts/${NAME}" "${INSTALL_STAGE}/scripts/${NAME}" || fail_install "暂存脚本 ${NAME} 失败。"
done
for NAME in S99singbox.sh N99singbox.sh M99singbox.sh U99singbox.sh
do
    cp -f "${DIR}/init.d/${NAME}" "${INSTALL_STAGE}/init.d/${NAME}" || fail_install "暂存事件钩子 ${NAME} 失败。"
done
cp -f "${DIR}/uninstall.sh" "${INSTALL_STAGE}/scripts/uninstall_singbox.sh" || fail_install "暂存卸载脚本失败。"
cp -f "${DIR}/webs/Module_singbox.asp" "${INSTALL_STAGE}/webs/Module_singbox.asp" || fail_install "暂存 WebUI 失败。"
cp -f "${DIR}/res/icon-singbox.png" "${INSTALL_STAGE}/res/icon-singbox.png" || fail_install "暂存图标失败。"
for NAME in geosite-cn.srs geoip-cn.srs geoip-cn.txt
do
    cp -f "${DIR}/rules/${NAME}" "${INSTALL_STAGE}/rules/${NAME}" || fail_install "暂存规则 ${NAME} 失败。"
done
for LICENSE_FILE in "${DIR}"/licenses/*
do
    [ -f "${LICENSE_FILE}" ] || continue
    cp -f "${LICENSE_FILE}" "${INSTALL_STAGE}/licenses/" || fail_install "暂存许可证失败。"
done

chmod 755 "${INSTALL_STAGE}/bin/"* "${INSTALL_STAGE}/scripts/"* "${INSTALL_STAGE}/init.d/"* || \
    fail_install "设置可执行权限失败。"
chmod 644 "${INSTALL_STAGE}/webs/Module_singbox.asp" "${INSTALL_STAGE}/res/icon-singbox.png" \
    "${INSTALL_STAGE}/rules/"* "${INSTALL_STAGE}/licenses/"* 2>/dev/null
"${INSTALL_STAGE}/bin/sing-box" version >/dev/null 2>&1 || fail_install "暂存核心复检失败。"
"${INSTALL_STAGE}/bin/singbox-sub" version >/dev/null 2>&1 || fail_install "暂存订阅转换器复检失败。"

mv -f "${INSTALL_STAGE}/bin/sing-box" "${KSROOT}/bin/sing-box" || fail_install "安装核心失败。"
mv -f "${INSTALL_STAGE}/bin/singbox-sub" "${KSROOT}/bin/singbox-sub" || fail_install "安装订阅转换器失败。"
for NAME in singbox_base.sh singbox_service.sh singbox_generate.sh singbox_subscribe.sh singbox_config.sh singbox_status.sh singbox_hook.sh
do
    mv -f "${INSTALL_STAGE}/scripts/${NAME}" "${KSROOT}/scripts/${NAME}" || fail_install "安装脚本 ${NAME} 失败。"
done
for NAME in S99singbox.sh N99singbox.sh M99singbox.sh U99singbox.sh
do
    mv -f "${INSTALL_STAGE}/init.d/${NAME}" "${KSROOT}/init.d/${NAME}" || fail_install "安装事件钩子 ${NAME} 失败。"
done
mv -f "${INSTALL_STAGE}/scripts/uninstall_singbox.sh" "${KSROOT}/scripts/uninstall_singbox.sh" || fail_install "安装卸载脚本失败。"
mv -f "${INSTALL_STAGE}/webs/Module_singbox.asp" "${KSROOT}/webs/Module_singbox.asp" || fail_install "安装 WebUI 失败。"
mv -f "${INSTALL_STAGE}/res/icon-singbox.png" "${KSROOT}/res/icon-singbox.png" || fail_install "安装图标失败。"
for NAME in geosite-cn.srs geoip-cn.srs geoip-cn.txt
do
    mv -f "${INSTALL_STAGE}/rules/${NAME}" "${KSROOT}/singbox/rules/${NAME}" || fail_install "安装规则 ${NAME} 失败。"
done
for LICENSE_FILE in "${INSTALL_STAGE}"/licenses/*
do
    [ -f "${LICENSE_FILE}" ] || continue
    mv -f "${LICENSE_FILE}" "${KSROOT}/singbox/licenses/" || fail_install "安装许可证失败。"
done
rm -rf "${INSTALL_STAGE}" >/dev/null 2>&1
INSTALL_STAGE=

chmod 700 "${KSROOT}/configs/singbox" 2>/dev/null

"${KSROOT}/bin/sing-box" version >/dev/null 2>&1 || fail_install "安装后的核心复检失败。"
"${KSROOT}/bin/singbox-sub" version >/dev/null 2>&1 || fail_install "安装后的订阅转换器复检失败。"

set_default() {
    DEFAULT_KEY=$1
    DEFAULT_VALUE=$2
    CURRENT_VALUE=$(dbus get "${DEFAULT_KEY}" 2>/dev/null)
    if [ -z "${CURRENT_VALUE}" ] || [ "${CURRENT_VALUE}" = null ]; then
        dbus set "${DEFAULT_KEY}=${DEFAULT_VALUE}"
    fi
}

set_default singbox_enable 0
set_default sbx_sub_url_1 ""
set_default sbx_sub_url_2 ""
set_default singbox_mode china_direct
set_default singbox_selected auto
set_default singbox_udp_enable 0
set_default singbox_log_level warn
set_default singbox_applied_mode "$(dbus get singbox_mode 2>/dev/null)"
set_default singbox_applied_selected "$(dbus get singbox_selected 2>/dev/null)"
set_default singbox_applied_udp_enable "$(dbus get singbox_udp_enable 2>/dev/null)"
set_default singbox_applied_log_level "$(dbus get singbox_log_level 2>/dev/null)"
set_default singbox_auto_update 0
set_default singbox_update_hour 4
set_default singbox_sub_last_ok 0
set_default singbox_sub_last_error ""
set_default singbox_last_error ""

# Subscription URLs use a non-API prefix: GET /_api/singbox_ must never return
# bearer URLs to the browser. Migrate early development keys once, then remove
# every legacy key that matches the public API prefix.
SECRET_URL_1=$(dbus get sbx_sub_url_1 2>/dev/null)
SECRET_URL_2=$(dbus get sbx_sub_url_2 2>/dev/null)
LEGACY_URL_1=$(dbus get singbox_sub_url_1 2>/dev/null)
LEGACY_URL_2=$(dbus get singbox_sub_url_2 2>/dev/null)
LEGACY_URL_SINGLE=$(dbus get singbox_subscription_url 2>/dev/null)
if [ -z "${SECRET_URL_1}" ] || [ "${SECRET_URL_1}" = null ]; then
    if [ -n "${LEGACY_URL_1}" ] && [ "${LEGACY_URL_1}" != null ]; then
        dbus set "sbx_sub_url_1=${LEGACY_URL_1}"
    elif [ -n "${LEGACY_URL_SINGLE}" ] && [ "${LEGACY_URL_SINGLE}" != null ]; then
        dbus set "sbx_sub_url_1=${LEGACY_URL_SINGLE}"
    fi
fi
if { [ -z "${SECRET_URL_2}" ] || [ "${SECRET_URL_2}" = null ]; } && \
   [ -n "${LEGACY_URL_2}" ] && [ "${LEGACY_URL_2}" != null ]; then
    dbus set "sbx_sub_url_2=${LEGACY_URL_2}"
fi
dbus remove singbox_sub_url_1 >/dev/null 2>&1
dbus remove singbox_sub_url_2 >/dev/null 2>&1
dbus remove singbox_subscription_url >/dev/null 2>&1

SECRET_URL_1=$(dbus get sbx_sub_url_1 2>/dev/null)
SECRET_URL_2=$(dbus get sbx_sub_url_2 2>/dev/null)
if [ -n "${SECRET_URL_1}" ] && [ "${SECRET_URL_1}" != null ]; then
    dbus set singbox_sub_url_1_set=1
else
    dbus set singbox_sub_url_1_set=0
fi
if [ -n "${SECRET_URL_2}" ] && [ "${SECRET_URL_2}" != null ]; then
    dbus set singbox_sub_url_2_set=1
else
    dbus set singbox_sub_url_2_set=0
fi

CORE_VERSION=$(printf '%s\n' "${CORE_INFO}" | sed -n 's/^sing-box version //p' | sed -n '1p')
dbus set singbox_ipv6_proxy=0
dbus set singbox_platform=hnd-v8-aarch64
dbus set singbox_target_model=RT-AX86U_PRO
dbus set "singbox_core_version=${CORE_VERSION}"
dbus set "singbox_version=${PLVER}"
dbus set "softcenter_module_singbox_version=${PLVER}"
dbus set softcenter_module_singbox_install=1
dbus set softcenter_module_singbox_name=singbox
dbus set "softcenter_module_singbox_title=${TITLE}"
dbus set "softcenter_module_singbox_description=${DESCRIPTION}"

if [ -r "${KSROOT}/configs/singbox/nodes.json" ]; then
    "${KSROOT}/bin/singbox-sub" list --nodes "${KSROOT}/configs/singbox/nodes.json" \
        --output /tmp/upload/singbox_nodes.json >/dev/null 2>&1 || true
fi
. "${KSROOT}/scripts/singbox_base.sh"
sb_sync_schedule
SCHEDULE_REMOVED=0

if [ "${WAS_ENABLED}" = 1 ] && [ "$(sb_dbus_get singbox_mode)" = direct ]; then
    dbus set singbox_enable=1
    if "${KSROOT}/scripts/singbox_service.sh" start upgrade >/dev/null 2>&1; then
        dbus set singbox_runtime_status=direct-bypass
        dbus set singbox_last_error=""
    else
        if "${KSROOT}/scripts/singbox_service.sh" stop upgrade-direct-failed >/dev/null 2>&1; then
            dbus set singbox_enable=0
            dbus set singbox_runtime_status=upgrade-error
            dbus set "singbox_last_error=升级后未能进入直连旁路，已安全停止并禁用插件"
        else
            dbus set singbox_enable=1
            dbus set singbox_runtime_status=upgrade-error-attached
            dbus set "singbox_last_error=升级后启动异常且未能安全停止；保留核心和规则供重试"
        fi
    fi
elif [ "${WAS_ENABLED}" = 1 ] && [ -r "${KSROOT}/configs/singbox/nodes.json" ]; then
    dbus set singbox_enable=1
    if "${KSROOT}/scripts/singbox_generate.sh" "${KSROOT}/configs/singbox/nodes.json" "${SB_RUNTIME}/install-config.json" >/dev/null 2>&1 && \
       sb_atomic_copy "${SB_RUNTIME}/install-config.json" "${KSROOT}/configs/singbox/config.json" 600; then
        if "${KSROOT}/scripts/singbox_service.sh" start upgrade >/dev/null 2>&1; then
            dbus set singbox_runtime_status=running
            dbus set singbox_last_error=""
        elif "${KSROOT}/scripts/singbox_service.sh" stop upgrade-start-failed >/dev/null 2>&1; then
            dbus set singbox_enable=0
            dbus set singbox_runtime_status=upgrade-error
            dbus set "singbox_last_error=升级后启动失败，已安全停止并保持直连"
        else
            dbus set singbox_enable=1
            dbus set singbox_runtime_status=upgrade-error-attached
            dbus set "singbox_last_error=升级后启动异常且未能安全停止；保留新配置、核心和规则供重试"
        fi
    else
        dbus set singbox_enable=0
        dbus set singbox_runtime_status=upgrade-error
        dbus set "singbox_last_error=升级后配置生成或写入失败，当前保持直连"
    fi
else
    dbus set singbox_enable=0
    dbus set singbox_runtime_status=stopped
fi
rm -f "${SB_RUNTIME}/install-config.json" >/dev/null 2>&1
ENABLE_SUSPENDED=0
trap - 1 2 15
release_manage_lock

printf '%s\n' "singbox: 安装完成。首次安装保持关闭，请进入 WebUI 配置订阅后手动启用。"
rm -rf "/tmp/${MODULE}" "/tmp/${MODULE}.tar.gz" >/dev/null 2>&1
exit 0
