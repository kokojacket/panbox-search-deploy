#!/usr/bin/env bash
# panbox-search-go.sh 的离线测试：用假的 docker 记录调用，不需要 Docker 守护进程。
set -euo pipefail
# 调用方环境（如 CI 实测工作流）里的开关不能影响离线断言
unset PANBOX_GO_ASSUME_YES PANBOX_GO_DIR PANBOX_IMAGE APP_PORT MYSQL_PASSWORD MYSQL_ROOT_PASSWORD

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

BIN_DIR="$TMP_DIR/bin"
STATE_DIR="$TMP_DIR/state"
INSTALL_DIR="$TMP_DIR/opt/panbox-search-go"
mkdir -p "$BIN_DIR" "$STATE_DIR"

cat > "$BIN_DIR/docker" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$STATE_DIR/calls.log"
case "$1" in
    info) exit 0 ;;
    inspect) echo healthy; exit 0 ;;
    image) echo "ghcr.io/kokojacket/panbox-search@sha256:test"; exit 0 ;;
    compose)
        shift
        case "$1" in
            version) exit 0 ;;
            exec)
                # 导入时 mysql 从标准输入读取，保存下来供断言。
                if [ "${*: -1}" = "panbox-search" ]; then
                    cat > "$STATE_DIR/imported.sql"
                fi
                exit 0
                ;;
        esac
        exit 0
        ;;
esac
exit 0
SH
cat > "$BIN_DIR/sudo" <<'SH'
#!/usr/bin/env bash
echo "unexpected sudo: $*" >&2
exit 1
SH
chmod +x "$BIN_DIR/docker" "$BIN_DIR/sudo"

export PATH="$BIN_DIR:$PATH" STATE_DIR PANBOX_GO_DIR="$INSTALL_DIR" PANBOX_GO_SKIP_SELF_UPDATE=1 \
    PANBOX_GO_HEALTH_TRIES=1 PANBOX_GO_HEALTH_SLEEP=0 APP_PORT=18095

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

assert_contains() {
    grep -qF -- "$2" "$1" || fail "$1 缺少：$2"
}

assert_not_contains() {
    if grep -qF -- "$2" "$1"; then
        fail "$1 不应包含：$2"
    fi
}

# 1. 新装：生成配置、拉镜像、用 root 单次容器修复卷，再启动并等待健康检查。
bash "$ROOT_DIR/panbox-search-go.sh" install > "$TMP_DIR/install.out"
ENV_FILE="$INSTALL_DIR/.env"
COMPOSE="$INSTALL_DIR/docker-compose.yml"
for d in app/runtime app/data app/uploads app/install mysql-8.4 redis; do
    [ -d "$INSTALL_DIR/$d" ] || fail "缺少目录 $d"
done
assert_contains "$ENV_FILE" "APP_PORT=18095"
assert_contains "$ENV_FILE" "PANBOX_IMAGE=ghcr.io/kokojacket/panbox-search:go"
assert_contains "$ENV_FILE" "SYSTEM_SALT=Panbox Search"
assert_contains "$ENV_FILE" "PANBOX_JOBS_ENABLED=true"
assert_contains "$ENV_FILE" "OPENILINK_POLLER_ENABLED=false"
grep -qE '^MYSQL_PASSWORD=[0-9a-f]{32}$' "$ENV_FILE" || fail "数据库密码未随机生成"
[ "$(stat -c %a "$ENV_FILE" 2>/dev/null || stat -f %Lp "$ENV_FILE")" = 600 ] || fail ".env 权限应为 600"
assert_contains "$COMPOSE" 'image: ${PANBOX_IMAGE:-ghcr.io/kokojacket/panbox-search:go}'
assert_contains "$COMPOSE" "image: mysql:8.4"
assert_contains "$COMPOSE" "./app/install:/var/www/html/public/install"
assert_not_contains "$COMPOSE" "APACHE_"
assert_not_contains "$COMPOSE" "PHP_MEMORY_LIMIT"
assert_not_contains "$COMPOSE" "openilink-poller"
assert_not_contains "$COMPOSE" "user: \"0"
CALLS="$STATE_DIR/calls.log"
grep -n '' "$CALLS" > "$TMP_DIR/numbered"
pull="$(grep -n '^compose pull$' "$CALLS" | cut -d: -f1)"
repair="$(grep -n '^compose run --rm --no-deps --user 0 app entrypoint --repair-volumes$' "$CALLS" | cut -d: -f1)"
up="$(grep -n '^compose up -d --remove-orphans$' "$CALLS" | cut -d: -f1)"
[ -n "$pull" ] && [ -n "$repair" ] && [ -n "$up" ] && [ "$pull" -lt "$repair" ] && [ "$repair" -lt "$up" ] || fail "install 顺序应为 pull → repair → up"
assert_contains "$CALLS" "inspect --format {{.State.Health.Status}} panbox-search-go-app"
assert_contains "$TMP_DIR/install.out" "sha256:test"

# 2. 再次 update：保留自定义值，补齐缺失项。
sed -i.bak 's/^REDIS_MAXMEMORY=.*/REDIS_MAXMEMORY=256mb/' "$ENV_FILE"
sed -i.bak '/^GOMEMLIMIT=/d' "$ENV_FILE"
rm -f "$ENV_FILE.bak"
: > "$CALLS"
bash "$ROOT_DIR/panbox-search-go.sh" update > /dev/null
assert_contains "$ENV_FILE" "REDIS_MAXMEMORY=256mb"
assert_contains "$ENV_FILE" "GOMEMLIMIT="
[ "$(grep -c '^APP_PORT=' "$ENV_FILE")" = 1 ] || fail "APP_PORT 不应重复"

# 3. import：确认后关闭后台任务，先停应用再重建库，写入安装锁，修复卷后启动。
printf 'CREATE TABLE qf_conf (id int);\n' | gzip > "$TMP_DIR/backup.sql.gz"
: > "$CALLS"
if printf 'no\n' | bash "$ROOT_DIR/panbox-search-go.sh" import "$TMP_DIR/backup.sql.gz" > /dev/null; then :; fi
[ ! -s "$CALLS" ] || fail "未确认时不应调用 docker"
PANBOX_GO_ASSUME_YES=1 bash "$ROOT_DIR/panbox-search-go.sh" import "$TMP_DIR/backup.sql.gz" > /dev/null
assert_contains "$ENV_FILE" "PANBOX_JOBS_ENABLED=false"
assert_contains "$ENV_FILE" "AUTOSAVE_SCHEDULER_ENABLED=false"
assert_contains "$ENV_FILE" "OPENILINK_POLLER_ENABLED=false"
[ "$(grep -c '^PANBOX_JOBS_ENABLED=' "$ENV_FILE")" = 1 ] || fail "PANBOX_JOBS_ENABLED 不应重复"
[ -f "$INSTALL_DIR/app/install/install.lock" ] || fail "缺少安装锁"
[ "$(cat "$STATE_DIR/imported.sql")" = "CREATE TABLE qf_conf (id int);" ] || fail "导入内容不一致"
stop="$(grep -n '^compose stop app$' "$CALLS" | cut -d: -f1)"
drop="$(grep -n 'DROP DATABASE IF EXISTS' "$CALLS" | cut -d: -f1)"
repair="$(grep -n 'entrypoint --repair-volumes$' "$CALLS" | cut -d: -f1)"
start="$(grep -n '^compose up -d --remove-orphans app$' "$CALLS" | cut -d: -f1)"
[ -n "$stop" ] && [ -n "$drop" ] && [ -n "$repair" ] && [ -n "$start" ] && [ "$stop" -lt "$drop" ] && [ "$drop" -lt "$repair" ] && [ "$repair" -lt "$start" ] || fail "import 顺序应为 stop → drop → repair → up"

# 4. 未知命令给出用法并失败。
if bash "$ROOT_DIR/panbox-search-go.sh" nope > /dev/null 2>&1; then
    fail "未知命令应失败"
fi

echo "panbox-search-go.sh tests passed"
