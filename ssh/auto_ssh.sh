#!/bin/bash

# --- 颜色定义 ---
INFO='\033[1;32m'    # 绿色
WARN='\033[0;33m'    # 黄色
ERROR='\033[1;31m'   # 红色
INPUT='\033[1;36m'   # 青色
RESET='\033[0m'      # 重置

# --- 默认配置 ---
WITH_BASE=1
WITH_DSH=1
DISABLE_PASS=1
INTERACTIVE=0

GITHUB_RAW_BASE="https://raw.githubusercontent.com/fox-baixi/linux/main/ssh"
GITHUB_MIRROR_BASE="https://ghfast.top/${GITHUB_RAW_BASE}"

IP_RULE='from="183.193.168.0/24,2409:8a1e:6f41::/48"'
KEY_IDENTIFIER="dsh"

usage() {
    cat <<EOF
用法: $(basename "$0") [选项]

默认行为（无参数）：
  全自动免确认配置基础公钥 (target_key.pub) + dsh 受限公钥 (dsh_key.pub)，
  并关闭 SSH 密码登录，最后校验并重启 SSH 服务。

可选参数：
      --no-dsh               跳过配置/更新 dsh 专属公钥（已存在则保留）
      --only-dsh, --no-base  仅配置/更新 dsh 专属公钥，不改动基础公钥与密码登录设置
      --keep-password        配置公钥但不关闭密码登录（别名: --no-disable-password）
  -i, --interactive          交互模式：先展示检测状态，确认后再执行变更
  -y, --auto                 全自动免确认模式（默认）
  -h, --help                 显示此帮助信息
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-dsh)
            WITH_DSH=0
            shift
            ;;
        --only-dsh|--no-base)
            WITH_BASE=0
            DISABLE_PASS=0
            shift
            ;;
        --keep-password|--no-disable-password)
            DISABLE_PASS=0
            shift
            ;;
        -i|--interactive)
            INTERACTIVE=1
            shift
            ;;
        -y|--auto)
            INTERACTIVE=0
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo -e "${ERROR}[错误] 未知参数: $1${RESET}"
            usage
            exit 1
            ;;
    esac
done

if [ "$WITH_BASE" -eq 0 ] && [ "$WITH_DSH" -eq 0 ] && [ "$DISABLE_PASS" -eq 0 ]; then
    echo -e "${WARN}[提示] 所有操作均已跳过，无需执行任何变更。${RESET}"
    exit 0
fi

# 权限与 sudo 判定（root 身份绝不使用 sudo，消除 unable to resolve host 警告）
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
    if command -v sudo >/dev/null 2>&1; then
        SUDO="sudo"
    else
        echo -e "${ERROR}[错误] 请以 root 身份运行，或安装 sudo 工具后重试！${RESET}"
        exit 1
    fi
fi

# 自愈修复 /etc/hosts 缺失主机名导致的解析警告
CURRENT_HOST=$(hostname 2>/dev/null)
if [ -n "$CURRENT_HOST" ] && ! grep -qE "(^|[[:space:]])${CURRENT_HOST}([[:space:]]|$)" /etc/hosts 2>/dev/null; then
    if [ "$(id -u)" -eq 0 ]; then
        echo "127.0.0.1 $CURRENT_HOST" >> /etc/hosts
    elif [ -n "$SUDO" ]; then
        echo "127.0.0.1 $CURRENT_HOST" | $SUDO tee -a /etc/hosts >/dev/null
    fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
SSH_DIR="$HOME/.ssh"
AUTH_KEYS="${SSH_DIR}/authorized_keys"

fetch_pubkey() {
    local label="$1"
    local filename="$2"
    local local_file="${SCRIPT_DIR}/${filename}"
    local raw_url="${GITHUB_RAW_BASE}/${filename}"
    local mirror_url="${GITHUB_MIRROR_BASE}/${filename}"
    local key=""

    if [ -f "$local_file" ]; then
        key=$(grep -v '^[[:space:]]*#' "$local_file" | grep -v '^[[:space:]]*$' | head -n 1)
    fi

    if [ -z "$key" ]; then
        echo -e "${INFO}[网络] 正在从 GitHub 获取 ${label}...${RESET}" >&2
        key=$(curl -fsSL --connect-timeout 5 "$raw_url" 2>/dev/null | grep -v '^[[:space:]]*#' | grep -v '^[[:space:]]*$' | head -n 1)
        if [ -z "$key" ]; then
            key=$(curl -fsSL --connect-timeout 5 "$mirror_url" 2>/dev/null | grep -v '^[[:space:]]*#' | grep -v '^[[:space:]]*$' | head -n 1)
        fi
    fi

    if [ -z "$key" ]; then
        echo -e "${ERROR}[错误] 无法获取 ${label}！请检查网络或确认仓库中是否存在 ssh/${filename}${RESET}" >&2
        exit 1
    fi

    echo "$key"
}

get_password_auth_status() {
    local status="yes"
    local check=""
    if command -v sshd >/dev/null 2>&1; then
        check=$(sshd -T 2>/dev/null | grep -i '^passwordauthentication ' | awk '{print $2}')
        if [ -n "$check" ]; then
            status="$check"
        fi
    fi
    if [ -z "$check" ] && [ -f /etc/ssh/sshd_config ]; then
        local raw
        raw=$(grep -iE '^[[:space:]]*PasswordAuthentication' /etc/ssh/sshd_config | tail -n 1 | awk '{print $2}')
        if [ -n "$raw" ]; then
            status=$(echo "$raw" | tr '[:upper:]' '[:lower:]')
        fi
    fi
    echo "$status"
}

check_has_keys() {
    if [ -f "$AUTH_KEYS" ] && grep -qE '(ssh-|ecdsa-|sk-)' "$AUTH_KEYS"; then
        echo "1"
        return
    fi
    echo "0"
}

is_dsh_line() {
    local line="$1"
    [[ "$line" =~ ^[[:space:]]*# ]] && return 1
    [[ -z "${line// }" ]] && return 1

    if echo "$line" | grep -qE "([[:space:]]|\"|^)${KEY_IDENTIFIER}(@|[[:space:]]|$)"; then
        return 0
    fi
    if [ -n "${DSH_KEY_BODY:-}" ] && echo "$line" | grep -qF "$DSH_KEY_BODY"; then
        return 0
    fi
    return 1
}

check_base_key_match() {
    local target_core="$1"
    if [ -f "$AUTH_KEYS" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            [[ "$line" =~ ^[[:space:]]*# ]] && continue
            [[ -z "${line// }" ]] && continue
            local line_core
            line_core=$(echo "$line" | awk '{print $1, $2}')
            if [ "$line_core" == "$target_core" ]; then
                echo "1"
                return
            fi
        done < "$AUTH_KEYS"
    fi
    echo "0"
}

# 返回状态: ok | outdated | missing
check_dsh_status() {
    local target_entry="$1"
    if [ ! -f "$AUTH_KEYS" ]; then
        echo "missing"
        return
    fi

    local count=0
    local matched=0
    while IFS= read -r line || [ -n "$line" ]; do
        if is_dsh_line "$line"; then
            count=$((count + 1))
            if [ "$line" == "$target_entry" ]; then
                matched=1
            fi
        fi
    done < "$AUTH_KEYS"

    if [ "$count" -eq 0 ]; then
        echo "missing"
    elif [ "$count" -eq 1 ] && [ "$matched" -eq 1 ]; then
        echo "ok"
    else
        echo "outdated"
    fi
}

ensure_ssh_files() {
    mkdir -p "$SSH_DIR"
    chmod 700 "$SSH_DIR"
    touch "$AUTH_KEYS"
    chmod 600 "$AUTH_KEYS"
}

apply_base_key() {
    local target_key="$1"
    ensure_ssh_files

    local dsh_lines=()
    while IFS= read -r line || [ -n "$line" ]; do
        if is_dsh_line "$line"; then
            dsh_lines+=("$line")
        fi
    done < "$AUTH_KEYS"

    local tmp_file
    tmp_file=$(mktemp "${AUTH_KEYS}.tmp.XXXXXX")
    echo "$target_key" > "$tmp_file"

    # 自动保留已存在的 dsh 专属密钥防止误删（若启用了 dsh 管理，后续 apply_dsh_key 会按需更新）
    if [ ${#dsh_lines[@]} -gt 0 ]; then
        for dline in "${dsh_lines[@]}"; do
            echo "$dline" >> "$tmp_file"
        done
        if [ "$WITH_DSH" -eq 0 ]; then
            echo -e "${INFO}[保护] 检测到已存在 AI Agent 专属密钥 (${KEY_IDENTIFIER})，已自动安全保留！${RESET}"
        fi
    fi

    mv "$tmp_file" "$AUTH_KEYS"
    chmod 600 "$AUTH_KEYS"
    echo -e "${INFO}[成功] 基础公钥已配置: ${AUTH_KEYS} (权限 600)${RESET}"
}

apply_dsh_key() {
    local target_entry="$1"
    ensure_ssh_files

    local tmp_file
    tmp_file=$(mktemp "${AUTH_KEYS}.tmp.XXXXXX")
    while IFS= read -r line || [ -n "$line" ]; do
        if is_dsh_line "$line"; then
            continue
        fi
        echo "$line" >> "$tmp_file"
    done < "$AUTH_KEYS"

    [[ -s "$tmp_file" && "$(tail -c1 "$tmp_file")" != "" ]] && echo "" >> "$tmp_file"
    echo "$target_entry" >> "$tmp_file"

    mv "$tmp_file" "$AUTH_KEYS"
    chmod 600 "$AUTH_KEYS"
    echo -e "${INFO}[成功] ${KEY_IDENTIFIER} 专属公钥已配置并限制来源 IP！${RESET}"
}

disable_password_authentication() {
    echo -e "${INFO}[配置] 正在关闭密码登录...${RESET}"
    local conf_d="/etc/ssh/sshd_config.d"
    local conf_file="/etc/ssh/sshd_config"

    if [ -d "$conf_d" ]; then
        echo "PasswordAuthentication no" | $SUDO tee "${conf_d}/99-disable-password.conf" > /dev/null
    elif [ -f "$conf_file" ]; then
        if $SUDO grep -qE '^[[:space:]]*#?[[:space:]]*PasswordAuthentication' "$conf_file"; then
            $SUDO sed -i -E 's/^[[:space:]]*#?[[:space:]]*PasswordAuthentication.*/PasswordAuthentication no/' "$conf_file"
        else
            echo "PasswordAuthentication no" | $SUDO tee -a "$conf_file" > /dev/null
        fi
    fi
}

restart_sshd() {
    echo -e "${INFO}[检查] 校验 SSH 服务配置语法...${RESET}"
    if command -v sshd >/dev/null 2>&1; then
        if ! $SUDO sshd -t; then
            echo -e "${ERROR}[错误] sshd 配置检查未通过，取消重启服务！${RESET}"
            return 1
        fi
    fi

    echo -e "${INFO}[重启] 自动重启 SSH 服务以使配置生效...${RESET}"
    if $SUDO systemctl restart sshd 2>/dev/null || $SUDO systemctl restart ssh 2>/dev/null || $SUDO service ssh restart 2>/dev/null; then
        echo -e "${INFO}[成功] SSH 服务已成功重启生效。${RESET}"
    else
        echo -e "${WARN}[警告] 自动重启 SSH 服务失败，请手动重启 ssh 服务${RESET}"
    fi
}

user_prompt() {
    local prompt_msg="$1"
    local var_name="$2"
    if [ -t 0 ]; then
        read -r -p "$(echo -e "$prompt_msg")" "$var_name"
    elif [ -r /dev/tty ]; then
        read -r -p "$(echo -e "$prompt_msg")" "$var_name" < /dev/tty
    else
        eval "$var_name='n'"
    fi
}

# --- 1. 按需获取目标公钥 ---
TARGET_KEY=""
TARGET_CORE=""
if [ "$WITH_BASE" -eq 1 ]; then
    TARGET_KEY=$(fetch_pubkey "基础公钥 (target_key.pub)" "target_key.pub")
    TARGET_CORE=$(echo "$TARGET_KEY" | awk '{print $1, $2}')
fi

DSH_TARGET_ENTRY=""
DSH_KEY_BODY=""
if [ "$WITH_DSH" -eq 1 ]; then
    DSH_RAW_KEY=$(fetch_pubkey "AI Agent 专属公钥 (dsh_key.pub)" "dsh_key.pub")
    PURE_PUB_KEY=$(echo "$DSH_RAW_KEY" | grep -oE '(ssh-|ecdsa-|sk-)[^[:space:]]+[[:space:]]+[^[:space:]]+([[:space:]]+.*)?$')
    [ -z "$PURE_PUB_KEY" ] && PURE_PUB_KEY="$DSH_RAW_KEY"
    DSH_TARGET_ENTRY="${IP_RULE} ${PURE_PUB_KEY}"
    DSH_KEY_BODY=$(echo "$PURE_PUB_KEY" | awk '{print $2}')
fi

# --- 2. 状态检测 ---
echo -e "\n${INFO}===========================================${RESET}"
echo -e "${INFO}       SSH 密钥与认证统一配置工具          ${RESET}"
echo -e "${INFO}===========================================${RESET}"

PASSWORD_STATUS=$(get_password_auth_status)
HAS_KEYS=$(check_has_keys)

NEED_BASE=0
if [ "$WITH_BASE" -eq 1 ]; then
    BASE_MATCH=$(check_base_key_match "$TARGET_CORE")
    [ "$BASE_MATCH" != "1" ] && NEED_BASE=1
fi

NEED_DSH=0
DSH_STATE="skipped"
if [ "$WITH_DSH" -eq 1 ]; then
    DSH_STATE=$(check_dsh_status "$DSH_TARGET_ENTRY")
    [ "$DSH_STATE" != "ok" ] && NEED_DSH=1
fi

NEED_DISABLE_PASS=0
if [ "$DISABLE_PASS" -eq 1 ] && [ "$PASSWORD_STATUS" == "yes" ]; then
    NEED_DISABLE_PASS=1
fi

# 状态展示
if [ "$PASSWORD_STATUS" == "yes" ] && [ "$HAS_KEYS" == "1" ]; then
    echo -e "${WARN}[认证状态] 当前处于: 密码 + 密钥 混合登录状态${RESET}"
elif [ "$PASSWORD_STATUS" == "yes" ]; then
    echo -e "${WARN}[认证状态] 当前处于: 纯密码登录状态${RESET}"
else
    echo -e "${INFO}[认证状态] 当前处于: 纯密钥登录状态 (已禁用密码登录)${RESET}"
fi

if [ "$WITH_BASE" -eq 1 ]; then
    if [ "$NEED_BASE" -eq 0 ]; then
        echo -e "${INFO}[基础公钥] 已匹配一致。${RESET}"
    else
        echo -e "${WARN}[基础公钥] 未配置或与目标公钥不符，待更新。${RESET}"
    fi
fi

if [ "$WITH_DSH" -eq 1 ]; then
    case "$DSH_STATE" in
        ok)
            echo -e "${INFO}[dsh 公钥] 已存在且配置与 IP 限制均为最新。${RESET}"
            ;;
        outdated)
            echo -e "${WARN}[dsh 公钥] 配置或 IP 限制规则已变更，待更新。${RESET}"
            ;;
        missing)
            echo -e "${WARN}[dsh 公钥] 未配置，待安全追加。${RESET}"
            ;;
    esac
fi

if [ "$NEED_BASE" -eq 0 ] && [ "$NEED_DSH" -eq 0 ] && [ "$NEED_DISABLE_PASS" -eq 0 ]; then
    echo -e "\n${INFO}[完成] 所有选定项目均已是最新状态，无需任何变更。${RESET}\n"
    exit 0
fi

# --- 3. 交互确认（仅 -i / --interactive 模式） ---
if [ "$INTERACTIVE" -eq 1 ]; then
    confirm="n"
    user_prompt "${INPUT}检测到上述待变更项，是否立即执行配置？[y/N]: ${RESET}" confirm
    case "$confirm" in
        [yY][eE][sS]|[yY])
            ;;
        *)
            echo -e "${INFO}[取消] 未对公钥或 SSH 配置做任何修改。${RESET}\n"
            exit 0
            ;;
    esac
fi

# --- 4. 执行变更 ---
NEED_RESTART=0

if [ "$NEED_BASE" -eq 1 ]; then
    echo -e "${INFO}[执行] 正在写入基础公钥...${RESET}"
    apply_base_key "$TARGET_KEY"
    NEED_RESTART=1
fi

if [ "$NEED_DSH" -eq 1 ]; then
    echo -e "${INFO}[执行] 正在配置 ${KEY_IDENTIFIER} 专属受限公钥...${RESET}"
    apply_dsh_key "$DSH_TARGET_ENTRY"
    NEED_RESTART=1
fi

if [ "$NEED_DISABLE_PASS" -eq 1 ]; then
    disable_password_authentication
    NEED_RESTART=1
fi

if [ "$NEED_RESTART" -eq 1 ]; then
    restart_sshd
fi

if [ "$WITH_DSH" -eq 1 ] && [ -f "$AUTH_KEYS" ]; then
    echo -e "\n${INFO}[dsh 配置] 当前生效的 ${KEY_IDENTIFIER} 条目：${RESET}"
    grep -E "([[:space:]]|\"|^)${KEY_IDENTIFIER}(@|[[:space:]]|$)" "$AUTH_KEYS" 2>/dev/null || true
fi

echo -e "\n${INFO}[完成] SSH 配置已全部处理完毕！${RESET}\n"
