# 自用工具

# Linux 运维工具集

常用 Linux 自动化运维配置与初始化脚本。

## 目录与功能

### 1. SSH 密钥与认证管理 (`ssh/`)

- **基础公钥**：[`ssh/target_key.pub`](ssh/target_key.pub)
- **dsh 专属受限公钥**：[`ssh/dsh_key.pub`](ssh/dsh_key.pub)（自动附加来源 IP 限制规则）

#### 一键全自动执行（默认同时配置基础公钥 + dsh 公钥，并关闭密码登录）
```bash
bash <(curl -fsSL https://raw.githubusercontent.com/fox-baixi/linux/main/ssh/auto_ssh.sh)
```

#### 按需传参（不需要某项时加参数）
```bash
# 不配置 dsh 专属公钥（仅配置基础公钥并关闭密码登录，已存在的 dsh 密钥会自动保留）
bash <(curl -fsSL https://raw.githubusercontent.com/fox-baixi/linux/main/ssh/auto_ssh.sh) --no-dsh

# 仅配置/更新 dsh 专属公钥（不改动基础公钥与密码登录设置）
bash <(curl -fsSL https://raw.githubusercontent.com/fox-baixi/linux/main/ssh/auto_ssh.sh) --only-dsh

# 配置公钥但保留密码登录
bash <(curl -fsSL https://raw.githubusercontent.com/fox-baixi/linux/main/ssh/auto_ssh.sh) --keep-password

# 交互确认模式（先展示当前状态，确认后再变更）
bash <(curl -fsSL https://raw.githubusercontent.com/fox-baixi/linux/main/ssh/auto_ssh.sh) -i

# 查看完整参数帮助
bash <(curl -fsSL https://raw.githubusercontent.com/fox-baixi/linux/main/ssh/auto_ssh.sh) --help
```


---

### 2. 系统初始化脚本 (`init.sh`)

Debian 系统自动化一键配置（WARP、BBR、ZRAM、Swap、Docker、时区校准与基础工具）。

- **一键执行命令**：
  ```bash
  bash <(curl -fsSL https://raw.githubusercontent.com/fox-baixi/linux/main/init.sh)
  ```

---

### 3. 备份安装器 (`backup-installer/`)

交互式系统与数据备份管理，详见 [backup-installer/README.md](backup-installer/README.md)。

- **一键执行命令**：
  ```bash
  bash <(curl -fsSL https://raw.githubusercontent.com/fox-baixi/linux/main/backup-installer/install.sh)
  ```
