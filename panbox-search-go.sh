#!/bin/bash

# ============================================
# Panbox-Search Go 版试用通道 - 部署脚本
# 独立安装目录、端口、容器名与网络，不覆盖正式版和 Beta。
# ============================================

set -euo pipefail

SCRIPT_VERSION="2026.12.20.2"
SELF_UPDATE_RESTARTED_ENV="PANBOX_SEARCH_GO_SCRIPT_SELF_UPDATED"
SCRIPT_URLS=(
    "https://gh-proxy.org/https://raw.githubusercontent.com/kokojacket/panbox-search-deploy/main/panbox-search-go.sh"
    "https://hk.gh-proxy.org/https://raw.githubusercontent.com/kokojacket/panbox-search-deploy/main/panbox-search-go.sh"
    "https://cdn.gh-proxy.org/https://raw.githubusercontent.com/kokojacket/panbox-search-deploy/main/panbox-search-go.sh"
    "https://edgeone.gh-proxy.org/https://raw.githubusercontent.com/kokojacket/panbox-search-deploy/main/panbox-search-go.sh"
    "https://raw.githubusercontent.com/kokojacket/panbox-search-deploy/main/panbox-search-go.sh"
)
PANBOX_DIR="${PANBOX_GO_DIR:-/opt/panbox-search-go}"
COMPOSE_FILE="docker-compose.yml"
APP_CONTAINER="panbox-search-go-app"
DEFAULT_IMAGE="ghcr.io/kokojacket/panbox-search:go"
DEFAULT_PORT=8095
COMPOSE_CMD=()
NEED_SUDO=false

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log() { echo -e "${GREEN}[$(date +'%Y-%m-%d %H:%M:%S')]${NC} $1"; }
error() { echo -e "${RED}[ERROR]${NC} $1" >&2; }
info() { echo -e "${BLUE}[INFO]${NC} $1"; }
warning() { echo -e "${YELLOW}[WARNING]${NC} $1"; }
success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }

# ---------- 脚本自更新（试用通道：检查失败只告警，不中断） ----------

download_with_retry() {
    local output_file="$1"
    shift
    local url
    for url in "$@"; do
        if curl -4 -fSsL --connect-timeout 3 --max-time 8 "$url" -o "$output_file" 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

check_self_update() {
    if [ "${PANBOX_GO_SKIP_SELF_UPDATE:-0}" = "1" ] || [ "${!SELF_UPDATE_RESTARTED_ENV:-0}" = "1" ] || [ ! -f "$0" ]; then
        return 0
    fi
    local script_path tmp_file remote_version
    script_path="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
    tmp_file="$(mktemp)"
    if ! download_with_retry "$tmp_file" "${SCRIPT_URLS[@]}"; then
        rm -f "$tmp_file"
        warning "无法检查脚本更新，继续使用当前版本 $SCRIPT_VERSION"
        return 0
    fi
    remote_version="$(grep -m1 '^SCRIPT_VERSION=' "$tmp_file" | sed -E 's/^SCRIPT_VERSION="?([^"[:space:]]+)"?.*/\1/')"
    if [ -z "$remote_version" ] || [ "$remote_version" = "$SCRIPT_VERSION" ] || ! bash -n "$tmp_file"; then
        rm -f "$tmp_file"
        return 0
    fi
    warning "检测到脚本更新：$SCRIPT_VERSION → $remote_version"
    cp "$script_path" "${script_path}.bak"
    chmod +x "$tmp_file"
    mv "$tmp_file" "$script_path"
    export "$SELF_UPDATE_RESTARTED_ENV=1"
    exec "$script_path" "$@"
}

# ---------- Docker 环境 ----------

check_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        error "未检测到 Docker，请先安装 Docker。"
        exit 1
    fi
    if docker info >/dev/null 2>&1; then
        NEED_SUDO=false
    elif sudo docker info >/dev/null 2>&1; then
        NEED_SUDO=true
    else
        error "无法执行 Docker 命令，请确认当前用户具备 Docker 权限。"
        exit 1
    fi
    if docker compose version >/dev/null 2>&1; then
        COMPOSE_CMD=(docker compose)
    elif command -v docker-compose >/dev/null 2>&1; then
        COMPOSE_CMD=(docker-compose)
    else
        error "未检测到 docker compose 或 docker-compose。"
        exit 1
    fi
}

as_docker() {
    if [ "$NEED_SUDO" = true ]; then
        sudo "$@"
    else
        "$@"
    fi
}

run_compose() {
    (cd "$PANBOX_DIR" && as_docker "${COMPOSE_CMD[@]}" "$@")
}

check_port() {
    local port="$1"
    if command -v ss >/dev/null 2>&1; then
        ss -tuln | grep -q ":${port} "
        return $?
    fi
    if command -v lsof >/dev/null 2>&1; then
        lsof -i ":${port}" >/dev/null 2>&1
        return $?
    fi
    return 1
}

find_available_port() {
    local port=$DEFAULT_PORT
    while [ "$port" -le 8188 ]; do
        if ! check_port "$port"; then
            echo "$port"
            return 0
        fi
        port=$((port + 1))
    done
    error "未找到可用端口，请手动设置 APP_PORT。"
    exit 1
}

# ---------- 目录与配置 ----------

create_directories() {
    if [ ! -d "$PANBOX_DIR" ]; then
        if mkdir -p "$PANBOX_DIR" 2>/dev/null; then
            :
        else
            sudo mkdir -p "$PANBOX_DIR"
            sudo chown "$(id -u):$(id -g)" "$PANBOX_DIR"
        fi
    fi
    # 应用卷由镜像内的 --repair-volumes 统一设为 33:33，这里不放宽成 777。
    local d
    for d in app/runtime app/data app/uploads app/install mysql-8.4 redis; do
        if [ ! -d "$PANBOX_DIR/$d" ]; then
            mkdir -p "$PANBOX_DIR/$d" 2>/dev/null || sudo mkdir -p "$PANBOX_DIR/$d"
        fi
    done
}

generate_password() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex 16
    else
        head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n'
    fi
}

set_env() {
    local key="$1" value="$2" file="$PANBOX_DIR/.env" tmp
    tmp="$(mktemp)"
    if grep -q "^${key}=" "$file"; then
        awk -v k="$key" -v v="$value" 'BEGIN{FS=OFS="="} $1==k{print k "=" v; next} {print}' "$file" > "$tmp"
    else
        cat "$file" > "$tmp"
        printf '%s=%s\n' "$key" "$value" >> "$tmp"
    fi
    cat "$tmp" > "$file"
    rm -f "$tmp"
}

ensure_env() {
    local key="$1" value="$2"
    if ! grep -q "^${key}=" "$PANBOX_DIR/.env"; then
        printf '%s=%s\n' "$key" "$value" >> "$PANBOX_DIR/.env"
        info "已补充 .env 配置：$key"
    fi
}

write_env_file() {
    local file="$PANBOX_DIR/.env"
    if [ ! -f "$file" ]; then
        local app_port="${APP_PORT:-$(find_available_port)}" old_umask
        old_umask="$(umask)"
        umask 077
        cat > "$file" <<EOF
# Panbox Search Go 版试用通道配置（docker compose 变量）
APP_PORT=${app_port}
# 可写成 ghcr.io/kokojacket/panbox-search:go@sha256:... 固定摘要
PANBOX_IMAGE=${PANBOX_IMAGE:-$DEFAULT_IMAGE}
MYSQL_PASSWORD=${MYSQL_PASSWORD:-$(generate_password)}
MYSQL_ROOT_PASSWORD=${MYSQL_ROOT_PASSWORD:-$(generate_password)}
EOF
        umask "$old_umask"
        success "已生成 .env，应用端口：${app_port}"
    else
        info ".env 已存在，保留现有配置。"
    fi
    # 与正式版 compose 固定值一致，导入正式库副本后后台密码校验才能通过。
    ensure_env SYSTEM_SALT "Panbox Search"
    ensure_env SITE_NAME "Panbox Search"
    ensure_env CACHE_DRIVER redis
    ensure_env REDIS_PASSWORD ""
    ensure_env REDIS_SELECT 0
    ensure_env REDIS_PREFIX "panbox-go:"
    ensure_env REDIS_MAXMEMORY 128mb
    ensure_env MYSQL_INNODB_BUFFER_POOL_SIZE 128M
    # 留空时按容器 CPU 与内存上限自动选择。
    ensure_env GOMAXPROCS ""
    ensure_env GOMEMLIMIT ""
    # 留空时镜像取 GOGC=50（稳态内存更低，CPU 多约 8%）；写 100 恢复 Go 默认。
    ensure_env GOGC ""
    # 后台任务：自动转存调度、临时资源清理、授权心跳、资源检测、进程内微信轮询。
    # 导入正式库副本时 import 会把它们全部关掉，避免与正式站同时操作网盘账号和微信绑定。
    ensure_env PANBOX_JOBS_ENABLED true
    ensure_env AUTOSAVE_SCHEDULER_ENABLED true
    ensure_env OPENILINK_POLLER_ENABLED false
}

write_compose_file() {
    cat > "$PANBOX_DIR/$COMPOSE_FILE" <<'YAML'
# 由 panbox-search-go.sh 生成，update 时会覆盖；自定义值请写在 .env。
services:
  app:
    image: ${PANBOX_IMAGE:-ghcr.io/kokojacket/panbox-search:go}
    container_name: panbox-search-go-app
    ports:
      - "${APP_PORT:-8095}:80"
    environment:
      - DB_HOST=mysql
      - DB_PORT=3306
      - DB_NAME=panbox-search
      - DB_USER=panbox-search
      - DB_PASSWORD=${MYSQL_PASSWORD:?请在 .env 设置 MYSQL_PASSWORD}
      - DB_PREFIX=qf_
      - APP_TIMEZONE=Asia/Shanghai
      - SYSTEM_SALT=${SYSTEM_SALT:-Panbox Search}
      - SITE_NAME=${SITE_NAME:-Panbox Search}
      - CACHE_DRIVER=${CACHE_DRIVER:-redis}
      - REDIS_HOST=redis
      - REDIS_PORT=6379
      - REDIS_PASSWORD=${REDIS_PASSWORD:-}
      - REDIS_SELECT=${REDIS_SELECT:-0}
      - REDIS_PREFIX=${REDIS_PREFIX:-panbox-go:}
      - GOMAXPROCS=${GOMAXPROCS:-}
      - GOMEMLIMIT=${GOMEMLIMIT:-}
      - GOGC=${GOGC:-}
      - PANBOX_JOBS_ENABLED=${PANBOX_JOBS_ENABLED:-true}
      - AUTOSAVE_SCHEDULER_ENABLED=${AUTOSAVE_SCHEDULER_ENABLED:-true}
      - OPENILINK_POLLER_ENABLED=${OPENILINK_POLLER_ENABLED:-false}
    volumes:
      - ./app/runtime:/var/www/html/runtime
      - ./app/data:/var/www/html/data
      - ./app/uploads:/var/www/html/public/uploads
      - ./app/install:/var/www/html/public/install
    depends_on:
      - mysql
      - redis
    networks:
      - panbox-search-go-network
    restart: unless-stopped
    stop_grace_period: 60s
    logging: &default-logging
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"

  mysql:
    image: mysql:8.4
    container_name: panbox-search-go-mysql
    environment:
      - MYSQL_ROOT_PASSWORD=${MYSQL_ROOT_PASSWORD:?请在 .env 设置 MYSQL_ROOT_PASSWORD}
      - MYSQL_DATABASE=panbox-search
      - MYSQL_USER=panbox-search
      - MYSQL_PASSWORD=${MYSQL_PASSWORD:?请在 .env 设置 MYSQL_PASSWORD}
      - TZ=Asia/Shanghai
    volumes:
      - ./mysql-8.4:/var/lib/mysql
    networks:
      - panbox-search-go-network
    restart: unless-stopped
    logging: *default-logging
    command:
      - --character-set-server=utf8mb4
      - --collation-server=utf8mb4_unicode_ci
      - --max_connections=200
      - --max_allowed_packet=128M
      - --performance-schema=OFF
      - --innodb-buffer-pool-size=${MYSQL_INNODB_BUFFER_POOL_SIZE:-128M}
      - --temptable-max-ram=64M
      - --skip-name-resolve
      - --binlog-expire-logs-seconds=172800
      - --binlog-row-image=MINIMAL

  redis:
    image: redis:7-alpine
    container_name: panbox-search-go-redis
    command: >
      sh -c "if [ -n \"$${REDIS_PASSWORD}\" ]; then
      redis-server --appendonly yes --maxmemory ${REDIS_MAXMEMORY:-128mb} --maxmemory-policy volatile-lru --requirepass \"$${REDIS_PASSWORD}\";
      else
      redis-server --appendonly yes --maxmemory ${REDIS_MAXMEMORY:-128mb} --maxmemory-policy volatile-lru;
      fi"
    environment:
      - REDIS_PASSWORD=${REDIS_PASSWORD:-}
    volumes:
      - ./redis:/data
    networks:
      - panbox-search-go-network
    restart: unless-stopped
    logging: *default-logging

networks:
  panbox-search-go-network:
    driver: bridge
YAML
}

# ---------- 运行 ----------

repair_volumes() {
    # 镜像没有 shell；用同一镜像的单次 root 容器把四个应用卷设为 33:33，日常服务仍以 33:33 运行。
    run_compose run --rm --no-deps --user 0 app entrypoint --repair-volumes
}

wait_healthy() {
    local i status=""
    for i in $(seq 1 "${PANBOX_GO_HEALTH_TRIES:-90}"); do
        status="$(as_docker docker inspect --format '{{.State.Health.Status}}' "$APP_CONTAINER" 2>/dev/null || true)"
        if [ "$status" = "healthy" ]; then
            success "应用健康检查通过"
            return 0
        fi
        sleep "${PANBOX_GO_HEALTH_SLEEP:-2}"
    done
    error "应用未在预期时间内通过健康检查（当前：${status:-未知}），最近日志如下："
    run_compose logs --tail 80 app || true
    return 1
}

mysql_root() {
    run_compose exec -T mysql sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot "$@"' mysql "$@"
}

wait_mysql() {
    local i
    for i in $(seq 1 90); do
        if run_compose exec -T mysql sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysqladmin -uroot ping' >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    error "MySQL 未就绪"
    return 1
}

prepare() {
    check_docker
    create_directories
    write_env_file
    write_compose_file
}

install_system() {
    log "安装 Panbox Search Go 版试用通道..."
    prepare
    run_compose pull
    repair_volumes
    run_compose up -d --remove-orphans
    wait_healthy
    show_info
}

update_system() {
    log "更新 Panbox Search Go 版试用通道..."
    prepare
    run_compose pull
    repair_volumes
    run_compose up -d --remove-orphans
    wait_healthy
    show_info
}

import_backup() {
    local file="${1:-}"
    if [ -z "$file" ] || [ ! -f "$file" ]; then
        error "用法：$0 import <正式站数据库备份.sql 或 .sql.gz>"
        exit 1
    fi
    if [ ! -f "$PANBOX_DIR/.env" ]; then
        error "请先执行 install。"
        exit 1
    fi
    warning "将清空 Go 试用通道自己的数据库（$PANBOX_DIR/mysql-8.4），再导入：$file"
    warning "正式站不会被修改。导入后会关闭全部后台任务和微信轮询，避免与正式站同时操作网盘和微信绑定。"
    if [ "${PANBOX_GO_ASSUME_YES:-0}" != "1" ]; then
        local answer
        read -r -p "输入 yes 继续：" answer
        if [ "$answer" != "yes" ]; then
            info "已取消"
            exit 0
        fi
    fi
    check_docker
    write_compose_file
    set_env PANBOX_JOBS_ENABLED false
    set_env AUTOSAVE_SCHEDULER_ENABLED false
    set_env OPENILINK_POLLER_ENABLED false
    run_compose stop app || true
    run_compose up -d mysql redis
    wait_mysql
    mysql_root -e 'DROP DATABASE IF EXISTS `panbox-search`; CREATE DATABASE `panbox-search` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci; GRANT ALL PRIVILEGES ON `panbox-search`.* TO `panbox-search`@`%`;'
    log "正在导入数据库..."
    case "$file" in
        *.gz) gzip -dc "$file" | mysql_root panbox-search ;;
        *) mysql_root panbox-search < "$file" ;;
    esac
    # 导入的库已经装好；保留锁文件，入口只做迁移，不再走自动安装。
    if [ ! -f "$PANBOX_DIR/app/install/install.lock" ]; then
        if ! date '+%Y-%m-%d %H:%M:%S' > "$PANBOX_DIR/app/install/install.lock" 2>/dev/null; then
            date '+%Y-%m-%d %H:%M:%S' | sudo tee "$PANBOX_DIR/app/install/install.lock" >/dev/null
        fi
    fi
    repair_volumes
    run_compose up -d --remove-orphans app
    wait_healthy
    success "导入完成。后台任务与微信轮询已关闭；确认不再与正式站共用网盘账号和微信绑定后，可在 .env 中打开再执行 restart。"
    show_info
}

manage_service() {
    check_docker
    if [ ! -f "$PANBOX_DIR/$COMPOSE_FILE" ]; then
        error "未找到 Go 试用通道安装目录：$PANBOX_DIR"
        exit 1
    fi
    case "$1" in
        start) run_compose up -d --remove-orphans ;;
        stop) run_compose stop -t 60 ;;
        restart) run_compose up -d --remove-orphans --force-recreate app ;;
        status) run_compose ps ;;
        logs) run_compose logs --tail 200 -f app ;;
    esac
}

show_info() {
    local app_port image digest
    app_port="$(grep '^APP_PORT=' "$PANBOX_DIR/.env" | cut -d= -f2)"
    image="$(grep '^PANBOX_IMAGE=' "$PANBOX_DIR/.env" | cut -d= -f2-)"
    digest="$(as_docker docker image inspect --format '{{index .RepoDigests 0}}' "$image" 2>/dev/null || true)"
    success "Panbox Search Go 版试用通道已启动"
    info "安装目录：$PANBOX_DIR"
    info "镜像：$image"
    if [ -n "$digest" ]; then
        info "当前摘要：$digest（正式切换前请把它写进 PANBOX_IMAGE 固定版本）"
    fi
    info "访问地址：http://服务器IP:${app_port}"
    info "查看日志：$0 logs"
}

main() {
    check_self_update "$@"
    case "${1:-install}" in
        install) install_system ;;
        update) update_system ;;
        import) import_backup "${2:-}" ;;
        start | stop | restart | status | logs) manage_service "$1" ;;
        *)
            echo "用法: $0 {install|update|import <备份文件>|start|stop|restart|status|logs}"
            exit 1
            ;;
    esac
}

main "$@"
