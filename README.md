# Panbox Search - 一键部署

> 多网盘资源管理与聚合搜索系统

## 🚀 快速部署

```bash
curl -fsSL https://raw.githubusercontent.com/kokojacket/panbox-search-deploy/main/panbox-search.sh -o panbox-search.sh
chmod +x panbox-search.sh
./panbox-search.sh
```

正式版默认使用 `mysql:8.4`，数据目录为 `/opt/panbox-search/mysql-8.4`。更新既有 MySQL 5.7 部署时，脚本会先停止全部容器，为旧目录生成带 SHA-256 校验的物理保护副本，再通过隔离的 MySQL 5.7 容器生成逻辑备份并导入全新的 8.4 数据目录。只有核心表与数据清单一致、迁移标记原子写入且应用运行链稳定复查通过后才会完成更新。

如果上一次迁移中断，旧 `mysql` 与不完整的 `mysql-8.4` 同时存在且没有迁移标记，再次执行 `./panbox-search.sh update` 或在菜单选择“更新”会自动重试恢复。部分 8.4 目录会重命名为 `mysql-8.4.failed-<时间戳>`，旧目录、物理副本、逻辑备份和错误日志均保留，不会直接删除或把 8.4 指向 5.7 物理目录；若现有 8.4 已具备历史基础表但仅缺少标记，脚本会停止并要求人工核对，避免把新数据回退到旧 5.7。

正式版与 Beta 默认保留最近 48 小时 MySQL binlog，并使用 `MINIMAL` 行镜像减少高频小字段更新的日志放大。可在对应安装目录的 `.env` 中覆盖：

```env
MYSQL_BINLOG_EXPIRE_LOGS_SECONDS=172800
MYSQL_BINLOG_ROW_IMAGE=MINIMAL
```

下次执行 `update` 时，旧安装会自动补齐缺失配置并重建 MySQL 容器使其生效；已有自定义值保持不变。过期清理由 MySQL 原生机制完成，部署脚本不会直接删除 binlog 文件。

OpenIlink Poller 的 worker ID 默认由每个实例自动生成；如自行设置 `OPENILINK_WORKER_ID`，必须保证各实例取值不同，避免破坏租约隔离。

### 小内存服务器（2 核 2G）

默认配置已按小内存服务器调优，安装或更新时自动生效：

- **应用容器**：Apache worker 为 `auto`，按内存选择 10（≤1.5G）、20（≤3G）或 32 个；PHP `memory_limit` 默认 256M。
- **MySQL**：关闭 `performance_schema`，`max_connections=200`，内部临时表内存封顶 64M；InnoDB 缓冲池由脚本按内存写入 `.env`。
- **Redis**：缓存上限 128mb。
- **Poller**：同时转发给 PHP 的消息最多 8 条。

需要调整时在 `.env` 中覆盖：

```env
APACHE_MAX_REQUEST_WORKERS=16
APACHE_SERVER_LIMIT=16
PHP_MEMORY_LIMIT=256M
MYSQL_INNODB_BUFFER_POOL_SIZE=256M
REDIS_MAXMEMORY=128mb
OPENILINK_BACKEND_CONCURRENCY=8
# 磁盘较慢时可设为 2：减少每次提交的磁盘刷写，代价是主机断电时可能丢失最近 1 秒写入
MYSQL_INNODB_FLUSH_LOG_AT_TRX_COMMIT=1
```

更新时，旧版本固定写入的 `APACHE_*=32/32/4/4/8` 默认值会自动改为 `auto`，自定义过的数值保持不变。3.181 及更早的应用镜像不认识 `auto`，脚本拉取镜像后会检查镜像自带的默认值，镜像不支持时把 `auto` 和缺省项改为按内存计算的同档位固定值，保证更新后 Apache 能正常启动。

## 🧪 Beta 测试版部署

Beta 版本已使用 PHP 8.4，并使用独立安装目录、容器名、网络与默认端口，不会覆盖正式版部署。直接运行脚本会显示交互菜单，更新时可自行选择是否备份数据库。

```bash
curl -fsSL https://raw.githubusercontent.com/kokojacket/panbox-search-deploy/main/panbox-search-beta.sh -o panbox-search-beta.sh
chmod +x panbox-search-beta.sh
./panbox-search-beta.sh
```

默认配置：

- 镜像：`kokojacket/panbox-search:beta`
- 数据库：`mysql:8.4`
- 安装目录：`/opt/panbox-search-beta`
- MySQL 8.4 数据目录：`/opt/panbox-search-beta/mysql-8.4`
- 默认端口：从 `8088` 开始自动查找可用端口

更新既有 MySQL 5.7 Beta 部署时采用与正式版相同的保护规则：旧库先生成物理保护副本和逻辑备份，部分 8.4 目录只归档不删除，清单与核心表校验通过后才写入迁移标记并启动应用。中断后再次执行 `./panbox-search-beta.sh update` 或在菜单选择“更新”会自动重试恢复；现有 8.4 基础表完整但标记缺失时同样拒绝自动回退。

## 🧪 PHP 8.4 独立验证部署

`php-8.4` 标签保留为独立验证通道，使用独立安装目录、容器名、网络与默认端口，不会覆盖正式版或 Beta 部署。

```bash
curl -fsSL https://raw.githubusercontent.com/kokojacket/panbox-search-deploy/main/panbox-search-php84.sh -o panbox-search-php84.sh
chmod +x panbox-search-php84.sh
./panbox-search-php84.sh
```

默认配置：

- 镜像：`kokojacket/panbox-search:php-8.4`
- 安装目录：`/opt/panbox-search-php84`
- 默认端口：从 `8094` 开始自动查找可用端口

## 🧪 Go 版试用通道

Go 版（`go` 分支）发布到 GHCR 的 `ghcr.io/kokojacket/panbox-search:go`，使用独立安装目录、容器名、网络与端口，不会覆盖正式版、Beta 或 PHP 8.4 验证部署。镜像不含 Apache、PHP、shell，单个 Go 进程即可提供前台、后台、API 与后台任务；微信轮询改为进程内，默认关闭，不再需要独立 Poller。

```bash
curl -fsSL https://raw.githubusercontent.com/kokojacket/panbox-search-deploy/main/panbox-search-go.sh -o panbox-search-go.sh
chmod +x panbox-search-go.sh
./panbox-search-go.sh install
```

默认配置：

- 镜像：`ghcr.io/kokojacket/panbox-search:go`（可在 `.env` 的 `PANBOX_IMAGE` 写成 `...:go@sha256:...` 固定摘要）
- 数据库：`mysql:8.4`，随机生成数据库密码
- 安装目录：`/opt/panbox-search-go`
- 默认端口：从 `8095` 开始自动查找可用端口
- 应用卷由镜像的 `entrypoint --repair-volumes` 单次 root 容器设为 `33:33`，日常服务以非 root 运行
- 资源档位：`GOMAXPROCS`、`GOMEMLIMIT` 留空时按容器 CPU 与内存自动选择；`APACHE_*`、`PHP_MEMORY_LIMIT` 不再生效

其他命令：`update`、`start`、`stop`、`restart`、`status`、`logs`。

GHCR 新发布的包默认是私有的：需要在 GitHub 的 Packages 设置里把 `panbox-search` 改为公开，或先在服务器上 `docker login ghcr.io`（使用只读 `read:packages` 令牌）。

### 用正式站数据演练

```bash
./panbox-search-go.sh import /path/to/panbox-search.sql.gz
```

`import` 只清空 Go 试用通道自己的数据库再导入备份，正式站不受影响。导入后会关闭自动转存调度、临时资源清理、授权心跳、资源检测与微信轮询（`.env` 中的 `PANBOX_JOBS_ENABLED`、`AUTOSAVE_SCHEDULER_ENABLED`、`OPENILINK_POLLER_ENABLED`），避免两套程序同时删除网盘临时资源或抢同一批微信绑定。确认试用通道使用自己的网盘账号和微信绑定后，再在 `.env` 打开并执行 `restart`。

---

## 📋 系统要求

- **操作系统**: Linux（推荐 Ubuntu/Debian/CentOS）
- **Docker**: >= 20.10
- **Docker Compose**: >= 2.0
- **应用镜像 PHP**: >= 8.4.27。更低版本存在 PHP2Shell 远程代码执行漏洞（CVE-2026-109618/109619），`update` 结束时会打印应用 PHP 版本，低于 8.4.27 时给出告警；也可执行 `docker exec panbox-search-app php -r 'echo PHP_VERSION;'`（Beta 为 `panbox-search-beta-app`）确认。

---

## 🎯 功能特性

- ✅ 自动检测环境
- ✅ 自动分配端口
- ✅ 交互式菜单
- ✅ 一键安装/更新/重启
- 默认启用 Redis 支撑搜索缓存、限流计数和自动封禁状态

---

## 缓存配置

Docker 部署默认使用 Redis，仅在容器内部网络访问，不暴露 Redis 端口。Redis 数据保存在 `/opt/panbox-search/redis/`。

如需回退到文件缓存，可在 `/opt/panbox-search/.env` 中设置：

```env
CACHE_DRIVER=file
```

修改后执行 `./panbox-search.sh restart` 重启服务。

---

## 📖 更多帮助

安装完成后，可使用以下命令：

```bash
./panbox-search.sh         # 交互式菜单
./panbox-search.sh start   # 启动服务
./panbox-search.sh stop    # 停止服务
./panbox-search.sh restart # 重启服务
```

---

## 📄 License

MIT License
