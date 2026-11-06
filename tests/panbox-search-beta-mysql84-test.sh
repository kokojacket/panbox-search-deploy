#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

INSTALL_DIR="$TMP_DIR/install"
STATE_DIR="$TMP_DIR/state"
BIN_DIR="$TMP_DIR/bin"
SCRIPT_UNDER_TEST="$TMP_DIR/panbox-search-beta.sh"
mkdir -p "$INSTALL_DIR/mysql" "$STATE_DIR" "$BIN_DIR"
touch "$INSTALL_DIR/mysql/ibdata1"
printf '%s\n' true > "$STATE_DIR/panbox-search-beta-mysql.running"
printf '%s\n' true > "$STATE_DIR/panbox-search-beta-app.running"
printf '%s\n' true > "$STATE_DIR/panbox-search-beta-openilink-poller.running"
printf '%s\n' 5.7.44 > "$STATE_DIR/mysql.version"

cat > "$INSTALL_DIR/docker-compose.yml" <<'YAML'
services:
  mysql:
    image: mysql:5.7
    volumes:
      - /opt/panbox-search-beta/mysql:/var/lib/mysql
YAML

cat > "$INSTALL_DIR/.env" <<'ENV'
APP_PORT=8088
PANBOX_POLLER_IMAGE=panbox-openilink-poller:beta
PANBOX_INTERNAL_TOKEN=test-token
OPENILINK_MAX_CONCURRENCY=300
OPENILINK_CLAIM_LIMIT=300
OPENILINK_LEASE_TTL=45
OPENILINK_POLL_TIMEOUT_MS=30000
OPENILINK_IDLE_SLEEP=3
OPENILINK_BACKEND_TIMEOUT=120
ENV

cat > "$BIN_DIR/docker" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

state_file() {
    printf '%s/%s.running\n' "$FAKE_DOCKER_STATE" "$1"
}

case "${1:-}" in
    info)
        exit 0
        ;;
    ps)
        ;;
    compose)
        shift
        case "${1:-}" in
            version)
                echo 'Docker Compose version v2.test'
                ;;
            pull)
                ;;
            config)
                sed -E 's/\$\{[A-Z_]+:-([^}]*)\}/\1/g' docker-compose.yml
                ;;
            down)
                printf '%s\n' false > "$(state_file panbox-search-beta-mysql)"
                printf '%s\n' false > "$(state_file panbox-search-beta-app)"
                printf '%s\n' false > "$(state_file panbox-search-beta-openilink-poller)"
                ;;
            up)
                printf '%s\n' true > "$(state_file panbox-search-beta-mysql)"
                if grep -q 'image: mysql:8.4' docker-compose.yml; then
                    printf '%s\n' 8.4.10 > "$FAKE_DOCKER_STATE/mysql.version"
                else
                    printf '%s\n' 5.7.44 > "$FAKE_DOCKER_STATE/mysql.version"
                fi
                last=""
                for arg in "$@"; do last="$arg"; done
                if [ "$last" != "mysql" ]; then
                    printf '%s\n' true > "$(state_file panbox-search-beta-app)"
                    printf '%s\n' true > "$(state_file panbox-search-beta-openilink-poller)"
                fi
                ;;
            *)
                ;;
        esac
        ;;
    image)
        test "${2:-}" = inspect
        test "${!#}" = kokojacket/panbox-search:beta
        if [ "${FAKE_APP_IMAGE_AUTO:-1}" = 1 ]; then echo 'APACHE_SERVER_LIMIT=auto'; else echo 'APACHE_SERVER_LIMIT=32'; fi
        ;;
    inspect)
        container=""
        for arg in "$@"; do container="$arg"; done
        file="$(state_file "$container")"
        if [ ! -f "$file" ]; then
            exit 1
        fi
        if [ "${2:-}" = "-f" ]; then
            if [[ "${3:-}" == *RestartCount* ]]; then echo 0; else cat "$file"; fi
        fi
        ;;
    run)
        container=""
        while [ "$#" -gt 0 ]; do
            if [ "$1" = --name ]; then container="${2:?}"; shift 2; else shift; fi
        done
        printf '%s\n' true > "$(state_file "$container")"
        echo fake-container-id
        ;;
    rm)
        container=""
        for arg in "$@"; do container="$arg"; done
        rm -f "$(state_file "$container")"
        ;;
    stop)
        container=""
        for arg in "$@"; do container="$arg"; done
        printf '%s\n' false > "$(state_file "$container")"
        ;;
    start)
        container="${2:?}"
        printf '%s\n' true > "$(state_file "$container")"
        ;;
    logs)
        ;;
    exec)
        shift
        container="${1:?}"
        shift
        joined="$*"
        if [[ "$joined" == *mysqladmin* ]]; then
            exit 0
        fi
        if [[ "$joined" == *'curl -fsS http://127.0.0.1/api'* ]]; then
            echo 'Hello World'
            exit 0
        fi
        if [[ "$joined" == *mysqldump* ]]; then
            for table in qf_conf qf_node qf_auth qf_source qf_schema_migrations qf_source_link qf_source_tag_relation qf_source_log qf_openilink_bind qf_saas_user; do
                printf 'CREATE TABLE `%s` (`id` int);\n' "$table"
            done
            exit 0
        fi
        if [[ "$joined" == *'php /var/www/html/think db:migrate'* ]]; then
            exit 0
        fi
        if [[ "$joined" == *'mysql -N '* ]]; then
            last=""
            for arg in "$@"; do last="$arg"; done
            case "$last" in
                *'SELECT VERSION()'*) cat "$FAKE_DOCKER_STATE/mysql.version" ;;
                *'table_name ='*) echo 1 ;;
                *'information_schema.tables'*) echo 33 ;;
                *'COUNT(*) FROM qf_conf'*) echo 171 ;;
                *'COUNT(*) FROM qf_source_link'*) echo 12 ;;
                *'COUNT(*) FROM qf_source_tag_relation'*) echo 15 ;;
                *'COUNT(*) FROM qf_source_log'*) echo 4 ;;
                *'COUNT(*) FROM qf_source'*) echo 9 ;;
                *'COUNT(*) FROM qf_openilink_bind'*) echo 2 ;;
                *'COUNT(*) FROM qf_saas_user'*) echo 1 ;;
                *) exit 1 ;;
            esac
            exit 0
        fi
        if [[ "$joined" == *'mysql -uroot '* ]]; then
            cat >/dev/null
            exit 0
        fi
        ;;
    *)
        exit 1
        ;;
esac
SH
chmod +x "$BIN_DIR/docker"

sed "s|^PANBOX_DIR=.*|PANBOX_DIR=\"$INSTALL_DIR\"|" "$ROOT_DIR/panbox-search-beta.sh" > "$SCRIPT_UNDER_TEST"
chmod +x "$SCRIPT_UNDER_TEST"

PATH="$BIN_DIR:$PATH" \
FAKE_DOCKER_STATE="$STATE_DIR" \
VERIFY_STABILITY_DELAY=0 \
PANBOX_SEARCH_BETA_SCRIPT_SELF_UPDATED=1 \
bash "$SCRIPT_UNDER_TEST" update

PATH="$BIN_DIR:$PATH" \
FAKE_DOCKER_STATE="$STATE_DIR" \
VERIFY_STABILITY_DELAY=0 \
PANBOX_SEARCH_BETA_SCRIPT_SELF_UPDATED=1 \
bash "$SCRIPT_UNDER_TEST" update

grep -q 'image: mysql:8.4' "$INSTALL_DIR/docker-compose.yml"
grep -q '/opt/panbox-search-beta/mysql-8.4:/var/lib/mysql' "$INSTALL_DIR/docker-compose.yml"
grep -Fq -- '--binlog-expire-logs-seconds=${MYSQL_BINLOG_EXPIRE_LOGS_SECONDS:-172800}' "$INSTALL_DIR/docker-compose.yml"
grep -Fq -- '--binlog-row-image=${MYSQL_BINLOG_ROW_IMAGE:-MINIMAL}' "$INSTALL_DIR/docker-compose.yml"
grep -q '^MYSQL_BINLOG_EXPIRE_LOGS_SECONDS=172800$' "$INSTALL_DIR/.env"
grep -q '^MYSQL_BINLOG_ROW_IMAGE=MINIMAL$' "$INSTALL_DIR/.env"
grep -q '^OPENILINK_LEASE_TTL=75$' "$INSTALL_DIR/.env"
grep -Eq '^MYSQL_INNODB_BUFFER_POOL_SIZE=(128M|256M|512M|1G)$' "$INSTALL_DIR/.env"
grep -q '^OPENILINK_BACKEND_CONCURRENCY=8$' "$INSTALL_DIR/.env"
grep -Fq -- '- APACHE_MAX_REQUEST_WORKERS=${APACHE_MAX_REQUEST_WORKERS:-auto}' "$INSTALL_DIR/docker-compose.yml"
grep -Fq -- '--performance-schema=${MYSQL_PERFORMANCE_SCHEMA:-OFF}' "$INSTALL_DIR/docker-compose.yml"
grep -Fq -- '- OPENILINK_BACKEND_CONCURRENCY=${OPENILINK_BACKEND_CONCURRENCY:-8}' "$INSTALL_DIR/docker-compose.yml"
if grep -q 'default-authentication-plugin' "$INSTALL_DIR/docker-compose.yml"; then exit 1; fi
test -f "$INSTALL_DIR/mysql/ibdata1"
grep -q '^mysql_version=8.4.10$' "$INSTALL_DIR/mysql-8.4-migration.info"
grep -q '^manifest=33:171:9:12:15:4:2:1$' "$INSTALL_DIR/mysql-8.4-migration.info"
backup_file="$(find "$INSTALL_DIR/backups" -name 'mysql-5.7-before-8.4-*.sql.gz' -print -quit)"
test -n "$backup_file"
gzip -t "$backup_file"
physical_backup="$(find "$INSTALL_DIR/backups" -name 'mysql-5.7-physical-*.tar.gz' -print -quit)"
test -n "$physical_backup"
tar -tzf "$physical_backup" >/dev/null
test -f "$physical_backup.sha256"
gzip -t "$INSTALL_DIR/backups/panbox-search-latest.sql.gz"

# 新镜像支持 auto 时保持 auto；旧镜像不认识 auto，更新后必须写成固定档位（缺省项也要补上）
for key in APACHE_SERVER_LIMIT APACHE_MAX_REQUEST_WORKERS APACHE_MAX_SPARE_SERVERS; do
    if grep -Eq "^${key}=[0-9]+$" "$INSTALL_DIR/.env"; then exit 1; fi
done
run_update_with_old_image() {
    PATH="$BIN_DIR:$PATH" \
    FAKE_DOCKER_STATE="$STATE_DIR" \
    FAKE_APP_IMAGE_AUTO=0 \
    VERIFY_STABILITY_DELAY=0 \
    PANBOX_SEARCH_BETA_SCRIPT_SELF_UPDATED=1 \
    bash "$SCRIPT_UNDER_TEST" update
}
assert_fixed_apache_tuning() {
    for key in APACHE_SERVER_LIMIT APACHE_MAX_REQUEST_WORKERS APACHE_START_SERVERS APACHE_MIN_SPARE_SERVERS APACHE_MAX_SPARE_SERVERS; do
        test "$(grep -c "^${key}=" "$INSTALL_DIR/.env")" = 1
        grep -Eq "^${key}=[0-9]+$" "$INSTALL_DIR/.env"
    done
}
run_update_with_old_image
assert_fixed_apache_tuning
grep -v '^APACHE_' "$INSTALL_DIR/.env" > "$INSTALL_DIR/.env.noapache"
mv "$INSTALL_DIR/.env.noapache" "$INSTALL_DIR/.env"
run_update_with_old_image
assert_fixed_apache_tuning

echo 'PASS panbox-search-beta MySQL 5.7 -> 8.4 migration and repeat update flow'
