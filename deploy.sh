#!/usr/bin/env bash
set -euo pipefail
umask 077

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
DATA_DIR="$SCRIPT_DIR/data/zerotier"
CONFIG_DIR="$DATA_DIR/config"
DIST_DIR="$DATA_DIR/dist"
UI_DIR="$DATA_DIR/ztncui"
ONE_DIR="$DATA_DIR/one"
BACKUP_DIR="$SCRIPT_DIR/backups"
CONTAINER_NAME=${CONTAINER_NAME:-myztplanet}
DOCKER_IMAGE=${DOCKER_IMAGE:-zerotier-planet:local}
ADMIN_BIND=${ADMIN_BIND:-127.0.0.1}
FILE_BIND=${FILE_BIND:-127.0.0.1}

die() { printf '错误：%s\n' "$*" >&2; exit 1; }

require_tools() {
    command -v docker >/dev/null || die '未找到 docker'
    docker info >/dev/null 2>&1 || die '无法连接 Docker 服务'
    docker image inspect "$DOCKER_IMAGE" >/dev/null 2>&1 ||
        die "未找到镜像 $DOCKER_IMAGE，请先按 README 构建"
}

container_exists() { docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; }

valid_port() {
    [[ $1 =~ ^[0-9]+$ ]] && (( ${#1} <= 5 )) && (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}

ask_port() {
    local label=$1 default=$2 value
    while true; do
        read -r -p "$label [$default]: " value
        value=${value:-$default}
        if valid_port "$value"; then
            printf '%s' "$((10#$value))"
            return
        fi
        printf '端口必须在 1 到 65535 之间。\n' >&2
    done
}

write_credentials() {
    local username password repeat
    while true; do
        read -r -p '管理用户名（字母、数字、_、.、-）: ' username
        if [[ $username =~ ^[A-Za-z0-9_.-]{1,64}$ ]] &&
            [[ $username != __proto__ && $username != constructor && $username != prototype ]]; then
            break
        fi
        printf '用户名格式不正确。\n' >&2
    done
    while true; do
        read -r -s -p '管理密码（至少 10 个字符）: ' password
        printf '\n'
        read -r -s -p '再次输入密码: ' repeat
        printf '\n'
        if (( ${#password} >= 10 && ${#password} <= 160 )) && [[ $password == "$repeat" ]]; then
            break
        fi
        printf '两次密码不一致，或密码长度不在 10 到 160 之间。\n' >&2
    done
    mkdir -p "$CONFIG_DIR"
    printf '%s\n%s\n' "$username" "$password" > "$CONFIG_DIR/admin_credentials"
    chmod 600 "$CONFIG_DIR/admin_credentials"
    unset password repeat
}

read_config() {
    local file
    for file in zerotier-one.port ztncui.port file_server.port ip_addr4 ip_addr6; do
        [[ -f "$CONFIG_DIR/$file" ]] || die "缺少配置文件：$file"
    done
    ZT_PORT=$(<"$CONFIG_DIR/zerotier-one.port")
    API_PORT=$(<"$CONFIG_DIR/ztncui.port")
    FILE_PORT=$(<"$CONFIG_DIR/file_server.port")
    IPV4=$(<"$CONFIG_DIR/ip_addr4")
    IPV6=$(<"$CONFIG_DIR/ip_addr6")
    valid_port "$ZT_PORT" && valid_port "$API_PORT" && valid_port "$FILE_PORT" || die '端口配置无效'
    [[ $ZT_PORT != "$API_PORT" && $ZT_PORT != "$FILE_PORT" && $API_PORT != "$FILE_PORT" ]] || die '三个端口必须不同'
    [[ -n $IPV4 || -n $IPV6 ]] || die 'IPv4 和 IPv6 不能同时为空'
}

run_container() {
    local image=$1
    docker run -d \
        --name "$CONTAINER_NAME" \
        --restart unless-stopped \
        -p "$ZT_PORT:$ZT_PORT/tcp" \
        -p "$ZT_PORT:$ZT_PORT/udp" \
        -p "$ADMIN_BIND:$API_PORT:$API_PORT/tcp" \
        -p "$FILE_BIND:$FILE_PORT:$FILE_PORT/tcp" \
        -e "IP_ADDR4=$IPV4" -e "IP_ADDR6=$IPV6" \
        -e "ZT_PORT=$ZT_PORT" -e "API_PORT=$API_PORT" \
        -e "FILE_SERVER_PORT=$FILE_PORT" \
        -v "$DIST_DIR:/app/dist" \
        -v "$UI_DIR:/app/ztncui" \
        -v "$ONE_DIR:/var/lib/zerotier-one" \
        -v "$CONFIG_DIR:/app/config" \
        "$image" >/dev/null
}

wait_ready() {
    local tries status file_status
    for ((tries=0; tries<30; tries++)); do
        status=$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || true)
        file_status=$(docker exec "$CONTAINER_NAME" sh -c "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$FILE_PORT/planet" 2>/dev/null || true)
        if [[ $status == true ]] &&
            [[ $file_status == 401 ]] &&
            docker exec "$CONTAINER_NAME" pidof zerotier-one >/dev/null 2>&1 &&
            docker exec "$CONTAINER_NAME" sh -c "curl -fsS -o /dev/null http://127.0.0.1:$API_PORT/login" >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    docker logs --tail 80 "$CONTAINER_NAME" >&2 || true
    return 1
}

install() {
    require_tools
    if container_exists; then die '容器已存在，请选择升级或重置密码'; fi
    if [[ -d $DATA_DIR ]] && [[ -n $(ls -A "$DATA_DIR") ]]; then
        read_config
        if [[ ! -f "$UI_DIR/src/etc/passwd" && ! -f "$CONFIG_DIR/admin_credentials" ]] ||
            { [[ -f "$UI_DIR/src/etc/passwd" ]] && cmp -s "$UI_DIR/src/etc/passwd" "$UI_DIR/src/etc/default.passwd"; }; then
            write_credentials
        fi
        printf '检测到已有数据，将直接复用。\n'
    else
        mkdir -p "$DIST_DIR" "$UI_DIR" "$ONE_DIR" "$CONFIG_DIR"
        ZT_PORT=$(ask_port 'ZeroTier 端口' 9994)
        API_PORT=$(ask_port '管理界面端口（HTTP）' 3443)
        FILE_PORT=$(ask_port '文件下载端口（HTTP）' 3000)
        [[ $ZT_PORT != "$API_PORT" && $ZT_PORT != "$FILE_PORT" && $API_PORT != "$FILE_PORT" ]] || die '三个端口必须不同'
        read -r -p '公网 IPv4（可留空）: ' IPV4
        read -r -p '公网 IPv6（可留空）: ' IPV6
        [[ -n $IPV4 || -n $IPV6 ]] || die 'IPv4 和 IPv6 不能同时为空'
        printf '%s\n' "$ZT_PORT" > "$CONFIG_DIR/zerotier-one.port"
        printf '%s\n' "$API_PORT" > "$CONFIG_DIR/ztncui.port"
        printf '%s\n' "$FILE_PORT" > "$CONFIG_DIR/file_server.port"
        printf '%s\n' "$IPV4" > "$CONFIG_DIR/ip_addr4"
        printf '%s\n' "$IPV6" > "$CONFIG_DIR/ip_addr6"
        write_credentials
    fi
    run_container "$DOCKER_IMAGE"
    wait_ready || die '容器未能正常启动，数据已保留'
    info
}

backup_data() {
    command -v tar >/dev/null || { printf '备份需要 tar\n' >&2; return 1; }
    mkdir -p "$BACKUP_DIR"
    local target="$BACKUP_DIR/zerotier-$(date +%Y%m%d-%H%M%S)-$$.tar.gz"
    local temporary
    temporary=$(mktemp "$BACKUP_DIR/.snapshot.XXXXXXXX") || return 1
    if ! tar -czf "$temporary" -C "$DATA_DIR" . || ! tar -tzf "$temporary" >/dev/null; then
        rm -f -- "$temporary"
        printf '备份创建或完整性校验失败\n' >&2
        return 1
    fi
    mv -- "$temporary" "$target" || return 1
    LAST_BACKUP=$target
    printf '备份已保存：%s\n' "$target"
}

valid_snapshot_data() {
    local root=$1 file
    for file in one/identity.secret one/identity.public one/previous.c25519 \
        one/current.c25519 dist/planet ztncui/src/etc/passwd \
        config/zerotier-one.port config/ztncui.port config/file_server.port; do
        [[ -s "$root/$file" ]] || { printf '快照缺少关键文件：%s\n' "$file" >&2; return 1; }
    done
}

restore_snapshot() {
    local archive=$1 staging failed
    [[ -f $archive ]] && tar -tzf "$archive" >/dev/null || {
        printf '备份文件不存在或校验失败：%s\n' "$archive" >&2
        return 1
    }
    staging=$(mktemp -d "$SCRIPT_DIR/data/.restore.XXXXXXXX") || return 1
    if ! tar -xzf "$archive" -C "$staging" || ! valid_snapshot_data "$staging"; then
        printf '备份解压或内容检查失败，当前数据未替换；检查 %s\n' "$staging" >&2
        return 1
    fi
    failed="$SCRIPT_DIR/data/.failed-upgrade.$(date +%Y%m%d-%H%M%S)-$$"
    [[ ! -e $failed ]] || return 1
    mv -- "$DATA_DIR" "$failed" || return 1
    if ! mv -- "$staging" "$DATA_DIR"; then
        mv -- "$failed" "$DATA_DIR" || true
        return 1
    fi
    LAST_FAILED_DATA=$failed
    printf '原始数据已从快照恢复；失败版本的数据保存在 %s\n' "$failed"
}

backup() {
    [[ -d $DATA_DIR ]] || die '没有可备份的数据'
    local was_running=false
    if container_exists && [[ $(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME") == true ]]; then
        was_running=true
        docker stop "$CONTAINER_NAME" >/dev/null
    fi
    local result=0
    backup_data || result=$?
    if [[ $was_running == true ]]; then docker start "$CONTAINER_NAME" >/dev/null; fi
    (( result == 0 )) || die '备份失败'
}

upgrade() {
    require_tools
    container_exists || die '容器不存在，请先安装'
    read_config
    valid_snapshot_data "$DATA_DIR" || die '数据不完整，升级前请从备份修复'
    local old_image
    old_image=$(docker inspect -f '{{.Image}}' "$CONTAINER_NAME")
    docker stop "$CONTAINER_NAME" >/dev/null
    if ! backup_data; then
        docker start "$CONTAINER_NAME" >/dev/null
        die '备份失败，旧容器已恢复'
    fi
    if [[ -f "$UI_DIR/src/etc/passwd" ]] && cmp -s "$UI_DIR/src/etc/passwd" "$UI_DIR/src/etc/default.passwd"; then
        printf '检测到旧版默认管理账号，请设置新的用户名与密码。\n'
        write_credentials
    fi
    docker rm "$CONTAINER_NAME" >/dev/null
    if ! run_container "$DOCKER_IMAGE" || ! wait_ready; then
        if container_exists; then
            docker rm -f "$CONTAINER_NAME" >/dev/null ||
                die "无法删除失败的新容器；备份位于 $LAST_BACKUP，当前数据未替换"
        fi
        restore_snapshot "$LAST_BACKUP" ||
            die "数据自动恢复失败；备份位于 $LAST_BACKUP，旧容器尚未启动"
        read_config
        run_container "$old_image" || die "旧镜像启动失败；备份位于 $LAST_BACKUP"
        wait_ready || die "原始数据已恢复，但旧服务未就绪；备份位于 $LAST_BACKUP"
        die "升级失败；已从 $LAST_BACKUP 恢复原始数据并确认旧服务就绪"
    fi
    info
}

reset_password() {
    container_exists || die '容器不存在'
    docker exec "$CONTAINER_NAME" test -f /app/init_credentials.js >/dev/null 2>&1 ||
        die '当前容器不支持安全重置，请先升级到本项目镜像'
    read_config
    docker stop "$CONTAINER_NAME" >/dev/null
    if ! backup_data; then
        docker start "$CONTAINER_NAME" >/dev/null
        die '备份失败，旧容器已恢复'
    fi
    write_credentials
    docker start "$CONTAINER_NAME" >/dev/null
    wait_ready || die '密码重置后容器未就绪，请检查日志'
    printf '管理员账号已更新。\n'
}

info() {
    read_config
    printf 'ZeroTier: %s/tcp 与 %s/udp\n' "$ZT_PORT" "$ZT_PORT"
    printf '管理界面: http://%s:%s/login\n' "$ADMIN_BIND" "$API_PORT"
    printf '文件服务: http://%s:%s/planet\n' "$FILE_BIND" "$FILE_PORT"
    printf '配置文件: %s\n' "$CONFIG_DIR"
    printf 'planet 与 moon: %s\n' "$DIST_DIR"
    printf '远程管理可使用 SSH 隧道：ssh -L %s:127.0.0.1:%s 用户@服务器\n' "$API_PORT" "$API_PORT"
    printf '下载凭据：bash deploy.sh token create [标签] [有效小时数]；其他操作见 README。\n'
}

token() {
    container_exists || die '容器不存在'
    [[ $(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME") == true ]] || die '容器未运行'
    docker exec "$CONTAINER_NAME" test -f /app/download_tokens.js >/dev/null 2>&1 ||
        die '当前容器不支持独立下载凭据，请先升级镜像'
    docker exec "$CONTAINER_NAME" node /app/download_tokens.js "$@"
}

uninstall() {
    container_exists || die '容器不存在'
    docker rm -f "$CONTAINER_NAME" >/dev/null
    printf '容器已删除。数据保留在 %s\n' "$DATA_DIR"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
case ${1:-menu} in
    install) install ;;
    upgrade) upgrade ;;
    backup) backup ;;
    token) shift; token "$@" ;;
    info) info ;;
    reset-password) reset_password ;;
    uninstall) uninstall ;;
    menu)
        printf '1. 安装或恢复\n2. 升级\n3. 备份\n4. 查看信息\n5. 修改用户名和密码\n6. 下载凭据列表\n7. 卸载容器（保留数据）\n0. 退出\n'
        read -r -p '请选择：' choice
        case $choice in
            1) install ;; 2) upgrade ;; 3) backup ;; 4) info ;;
            5) reset_password ;; 6) token list ;; 7) uninstall ;; 0) exit 0 ;;
            *) die '无效选项' ;;
        esac
        ;;
    *) die '用法：deploy.sh [install|upgrade|backup|info|reset-password|token|uninstall]' ;;
esac
fi
