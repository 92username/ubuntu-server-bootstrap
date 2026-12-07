#!/usr/bin/env bash
# Ubuntu Server 24.04 bootstrap. Sourceable for unit tests; main is the only entry point.
set -uo pipefail

APP_NAMES=('Docker Engine' 'Docker Compose Plugin' 'OpenSSH Server' 'Tailscale' 'UFW' 'Git' 'FFmpeg' 'ALSA Utils' 'Python 3 pip' 'Python 3 venv' 'htop' 'btop' 'lm-sensors' 'smartmontools' 'tmux' 'jq' 'rsync' 'USB Utils' 'ethtool' 'iotop' 'ncdu' 'iperf3')
APP_PACKAGES=('docker-ce docker-ce-cli containerd.io' 'docker-compose-plugin' 'openssh-server' 'tailscale' 'ufw' 'git' 'ffmpeg' 'alsa-utils' 'python3-pip' 'python3-venv' 'htop' 'btop' 'lm-sensors' 'smartmontools' 'tmux' 'jq' 'rsync' 'usbutils' 'ethtool' 'iotop' 'ncdu' 'iperf3')
APT_OPTIONS=(-y -o DPkg::Lock::Timeout=180 -o Acquire::Retries=3 -o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30 -o Dpkg::Options::=--force-confold)
LOG_DIR='' CURRENT_STEP='' LAST_LOG='' LAST_RC=0 START_SECONDS=0
SKIP_SERVICES=0 SMOKE_TEST=0 FINALIZED=0
RED='' GREEN='' YELLOW='' CYAN='' RESET=''
declare -A APP_STATUS=() APP_REASON=() APP_VERSION=()

usage() {
    printf '%s\n' 'Uso: sudo bash install.sh [opções]' \
        '  --no-color             Desativa cores (também respeita NO_COLOR).' \
        '  --log-dir DIRETORIO    Logs em diretório novo (padrão: /var/log/ubuntu-server-bootstrap/data-pid).' \
        '  --skip-services        Apenas instala/verifica pacotes; não gerencia serviços (containers).' \
        '  --docker-smoke-test    Também baixa/executa hello-world com timeout de 180s.' \
        '  -h, --help             Exibe esta ajuda; não precisa de root.'
}

say() { printf '%b%s%b\n' "$CYAN" "$*" "$RESET"; }
warn() { printf '%bAVISO: %s%b\n' "$YELLOW" "$*" "$RESET"; }

log_failure() {
    printf 'ERRO: falha ao gravar logs em %s. Verifique espaço/permissões.\n' "$LOG_DIR" >&2
    exit 74
}

# Capture stdout and stderr together: APT frequently prints errors to stdout.
# The complete failed step, not a guessed one-line cause, is the authoritative diagnostic.
run_step() {
    local title=$1 rc
    shift
    CURRENT_STEP=$title
    LAST_LOG="$LOG_DIR/steps/$(printf '%04d' "$STEP_NUMBER").log"
    STEP_NUMBER=$((STEP_NUMBER + 1))
    say "→ $title"
    printf '\n[%s] %s\n' "$(date --iso-8601=seconds)" "$title" >> "$LOG_DIR/install.log" || log_failure
    : > "$LAST_LOG" || log_failure
    "$@" > "$LAST_LOG" 2>&1
    rc=$?
    LAST_RC=$rc
    cat "$LAST_LOG" >> "$LOG_DIR/install.log" || log_failure
    if ((rc != 0)); then
        printf '\n[%s] %s (exit=%s) — %s\n' "$(date --iso-8601=seconds)" "$title" "$rc" "$LAST_LOG" >> "$LOG_DIR/errors.log" || log_failure
        cat "$LAST_LOG" >> "$LOG_DIR/errors.log" || log_failure
        warn "$title falhou (exit=$rc). Diagnóstico: $LAST_LOG"
        return "$rc"
    fi
    printf '%bOK%b %s\n' "$GREEN" "$RESET" "$title"
}

installed() { [[ $(dpkg-query -W -f='${Status}' "$1" 2>/dev/null) == 'install ok installed' ]]; }

record() {
    local index=$1 status=$2 reason=$3
    APP_STATUS[$index]=$status
    APP_REASON[$index]=$reason
}

check_packages() {
    local index=$1 package
    local -a packages
    read -r -a packages <<< "${APP_PACKAGES[$index]}"
    for package in "${packages[@]}"; do
        installed "$package" || return 1
    done
}

install_app() {
    local index=$1 rc package versions=''
    local -a packages
    read -r -a packages <<< "${APP_PACKAGES[$index]}"
    if run_step "Instalar ${APP_NAMES[$index]}" apt-get "${APT_OPTIONS[@]}" install "${packages[@]}"; then
        if check_packages "$index"; then
            for package in "${packages[@]}"; do
                versions+="$package=$(dpkg-query -W -f='${Version}' "$package") "
            done
            APP_VERSION[$index]=$versions
            record "$index" OK 'Pacotes instalados e verificados com dpkg.'
        else
            record "$index" FALHOU "APT retornou sucesso, mas dpkg não confirmou todos os pacotes; veja $LAST_LOG"
        fi
    else
        rc=$LAST_RC
        record "$index" FALHOU "APT falhou (exit=$rc); diagnóstico completo: $LAST_LOG"
    fi
}

fetch() {
    curl --fail --silent --show-error --location --retry 3 --connect-timeout 15 --max-time 120 "$1" -o "$2"
}

docker_repo() {
    local arch temp
    arch=$(dpkg --print-architecture) || return
    install -d -m 0755 /etc/apt/keyrings || return
    temp=$(mktemp "$LOG_DIR/docker-key.XXXXXX") || return
    fetch https://download.docker.com/linux/ubuntu/gpg "$temp" || return
    install -m 0644 "$temp" /etc/apt/keyrings/docker.asc || return
    printf 'Types: deb\nURIs: https://download.docker.com/linux/ubuntu\nSuites: noble\nComponents: stable\nArchitectures: %s\nSigned-By: /etc/apt/keyrings/docker.asc\n' "$arch" > /etc/apt/sources.list.d/docker.sources
}

tailscale_repo() {
    local temp
    install -d -m 0755 /usr/share/keyrings || return
    temp=$(mktemp "$LOG_DIR/tailscale-key.XXXXXX") || return
    fetch https://pkgs.tailscale.com/stable/ubuntu/noble.noarmor.gpg "$temp" || return
    install -m 0644 "$temp" /usr/share/keyrings/tailscale-archive-keyring.gpg || return
    printf '%s\n' 'deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/ubuntu noble main' > /etc/apt/sources.list.d/tailscale.list
}

activate_service() {
    local index=$1 unit=$2
    [[ ${APP_STATUS[$index]:-} == OK ]] || return 0
    if ((SKIP_SERVICES)); then
        APP_REASON[$index]+=' Serviço não testado (--skip-services).'
        return 0
    fi
    if ! run_step "Ativar/verificar serviço $unit" service_check "$unit"; then
        record "$index" FALHOU "Pacotes instalados, mas serviço $unit falhou; veja $LAST_LOG"
    fi
}

service_check() {
    systemctl enable --now "$1" && systemctl is-active --quiet "$1" && systemctl is-enabled --quiet "$1"
}

write_reports() (
    set -e
    local original_rc=$1 index status reason version elapsed hours minutes seconds failures=0 success=0
    elapsed=$((SECONDS - START_SECONDS))
    hours=$((elapsed / 3600)); minutes=$((elapsed % 3600 / 60)); seconds=$((elapsed % 60))
    printf 'aplicativo\tstatus\tversao\tmotivo\n' > "$LOG_DIR/results.tsv"
    : > "$LOG_DIR/failed-apps.log"
    : > "$LOG_DIR/summary.log"
    for index in "${!APP_NAMES[@]}"; do
        status=${APP_STATUS[$index]:-FALHOU}
        reason=${APP_REASON[$index]:-"Execução interrompida antes da conclusão; última etapa: $CURRENT_STEP (exit=$original_rc). Veja install.log."}
        version=${APP_VERSION[$index]:--}
        reason=${reason//$'\t'/ }; reason=${reason//$'\n'/ }
        printf '%s\t%s\t%s\t%s\n' "${APP_NAMES[$index]}" "$status" "$version" "$reason" >> "$LOG_DIR/results.tsv"
        printf '%-24s %-7s %s\n' "${APP_NAMES[$index]}" "$status" "$reason" >> "$LOG_DIR/summary.log"
        if [[ $status == OK ]]; then
            success=$((success + 1))
        else
            failures=$((failures + 1))
            printf '%s: %s\n' "${APP_NAMES[$index]}" "$reason" >> "$LOG_DIR/failed-apps.log"
        fi
    done
    if ((failures == 0)); then printf 'Nenhuma falha. Todos os 22 aplicativos foram instalados e verificados.\n' > "$LOG_DIR/failed-apps.log"; fi
    {
        printf '\nInício: %s\nFim: %s\n' "$START_DATE" "$(date --iso-8601=seconds)"
        printf 'Tempo total: %02dh %02dm %02ds (%ss)\n' "$hours" "$minutes" "$seconds" "$elapsed"
        printf 'Resultado: %s/22 OK; %s falhas.\n' "$success" "$failures"
        printf 'Logs: %s\n' "$LOG_DIR"
    } >> "$LOG_DIR/summary.log"
)

finalize() {
    local original_rc=$1 report_rc index failures=0
    ((FINALIZED)) && return
    FINALIZED=1
    # Call outside a conditional: the report subshell must honor errexit on every write.
    write_reports "$original_rc"
    report_rc=$?
    if ((report_rc != 0)); then
        printf 'ERRO: não foi possível gravar os relatórios em %s (exit=%s). Verifique espaço/permissões.\n' "$LOG_DIR" "$report_rc" >&2
        trap - EXIT
        exit 74
    fi
    for index in "${!APP_NAMES[@]}"; do
        if [[ ${APP_STATUS[$index]:-FALHOU} != OK ]]; then failures=$((failures + 1)); fi
    done
    cat "$LOG_DIR/summary.log" || { trap - EXIT; exit 74; }
    if [[ -e /var/run/reboot-required ]]; then warn 'O Ubuntu recomenda reinicialização; o script não reinicia sozinho.'; fi
    warn 'Tailscale: autentique depois com sudo tailscale up. UFW: estado/regras preservados; não foi ativado por este script.'
    warn 'Docker: use sudo docker; grupo docker não alterado. Portas publicadas por Docker podem contornar o UFW.'
    if ((failures > 0 || original_rc != 0)); then
        printf '%bInstalação incompleta. Consulte failed-apps.log e errors.log.%b\n' "$RED" "$RESET"
        trap - EXIT
        if ((original_rc != 0)); then exit "$original_rc"; fi
        exit 1
    fi
    printf '%bInstalação concluída.%b\n' "$GREEN" "$RESET"
}

main() {
    local no_color=0 index package docker_ready=1 tailscale_ready=1 docker_reason='' tailscale_reason=''
    local -a conflicts=()
    while (($#)); do
        case $1 in
            --no-color) no_color=1 ;;
            --log-dir) (($# >= 2)) || { printf 'Falta diretório para --log-dir.\n' >&2; return 2; }; LOG_DIR=$2; shift ;;
            --skip-services) SKIP_SERVICES=1 ;;
            --docker-smoke-test) SMOKE_TEST=1 ;;
            -h|--help) usage; return 0 ;;
            *) printf 'Opção desconhecida: %s\n' "$1" >&2; usage; return 2 ;;
        esac
        shift
    done
    if ((EUID != 0)); then printf 'Execute com sudo: sudo bash install.sh\n' >&2; return 2; fi
    # shellcheck disable=SC1091
    source /etc/os-release
    if [[ ${ID:-} != ubuntu || ${VERSION_ID:-} != 24.04 ]]; then
        printf 'Sistema não suportado: %s. Este script exige Ubuntu 24.04. Nenhuma alteração feita.\n' "${PRETTY_NAME:-desconhecido}" >&2
        return 2
    fi
    if [[ -t 1 && ! ${NO_COLOR+x} && $no_color == 0 && ${TERM:-dumb} != dumb ]]; then
        RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; CYAN=$'\033[36m'; RESET=$'\033[0m'
    fi
    umask 077
    # A single host-wide lock prevents simultaneous runs, including different log directories.
    exec 9>/var/lock/ubuntu-server-bootstrap.lock
    flock -n 9 || { printf 'Outro instalador já está em execução.\n' >&2; return 2; }
    LOG_DIR=${LOG_DIR:-/var/log/ubuntu-server-bootstrap/$(date +%Y%m%d-%H%M%S)-$$}
    if [[ -e $LOG_DIR ]]; then printf 'Use um diretório de logs NOVO: %s\n' "$LOG_DIR" >&2; return 2; fi
    mkdir -p "$LOG_DIR/steps" || return 2
    LOG_DIR=$(cd "$LOG_DIR" && pwd -P)
    : > "$LOG_DIR/install.log" || return 2
    : > "$LOG_DIR/errors.log" || return 2
    START_SECONDS=$SECONDS; START_DATE=$(date --iso-8601=seconds); STEP_NUMBER=1
    trap 'finalize "$?"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
    say 'Ubuntu Server 24.04 — instalação de 22 aplicativos'
    say "Logs: $LOG_DIR"
    # Mandatory strict update: do not silently continue with stale indexes.
    run_step 'Atualizar índices Ubuntu' apt-get "${APT_OPTIONS[@]}" -o APT::Update::Error-Mode=any update || return 1
    run_step 'Dependências e repositório Universe' apt-get "${APT_OPTIONS[@]}" install ca-certificates curl software-properties-common || return 1
    run_step 'Habilitar Universe' add-apt-repository -y --no-update universe || return 1
    run_step 'Atualizar índices com Universe' apt-get "${APT_OPTIONS[@]}" -o APT::Update::Error-Mode=any update || return 1
    # Avoid the iperf3 package's daemon prompt: client installed, server opt-in only.
    run_step 'iperf3 sem daemon automático' bash -o pipefail -c "printf 'iperf3 iperf3/start_daemon boolean false\\n' | debconf-set-selections" || return 1
    # Ubuntu applications remain installable even if an external repository fails.
    for index in "${!APP_NAMES[@]}"; do
        case $index in 0|1|3) continue ;; esac
        install_app "$index"
    done
    if ! run_step 'Configurar repositório oficial Docker' docker_repo; then
        docker_ready=0; docker_reason="Configuração do repositório falhou; veja $LAST_LOG"
    fi
    if ! run_step 'Configurar repositório oficial Tailscale' tailscale_repo; then
        tailscale_ready=0; tailscale_reason="Configuração do repositório falhou; veja $LAST_LOG"
    fi
    # Update each external repository separately, isolating errors from each other.
    if ((docker_ready)); then
        if ! run_step 'Atualizar índice Docker' apt-get "${APT_OPTIONS[@]}" -o APT::Update::Error-Mode=any -o APT::Get::List-Cleanup=0 -o Dir::Etc::sourcelist=sources.list.d/docker.sources -o Dir::Etc::sourceparts=- update; then
            docker_ready=0; docker_reason="Índice Docker indisponível; veja $LAST_LOG"
        fi
    fi
    if ((tailscale_ready)); then
        if ! run_step 'Atualizar índice Tailscale' apt-get "${APT_OPTIONS[@]}" -o APT::Update::Error-Mode=any -o APT::Get::List-Cleanup=0 -o Dir::Etc::sourcelist=sources.list.d/tailscale.list -o Dir::Etc::sourceparts=- update; then
            tailscale_ready=0; tailscale_reason="Índice Tailscale indisponível; veja $LAST_LOG"
        fi
    fi
    # Never remove existing runtimes automatically: this script targets fresh installs.
    for package in docker.io docker-compose docker-compose-v2 docker-doc docker-buildx podman-docker containerd runc; do
        if installed "$package"; then conflicts+=("$package"); fi
    done
    if ((${#conflicts[@]})); then
        docker_ready=0; docker_reason="Pacotes conflitantes presentes: ${conflicts[*]}. Não removidos por segurança; remova-os conscientemente e execute novamente."
    fi
    if ((docker_ready)); then
        install_app 0
        install_app 1
    else
        record 0 FALHOU "$docker_reason"; record 1 FALHOU "$docker_reason"
    fi
    if ((tailscale_ready)); then install_app 3; else record 3 FALHOU "$tailscale_reason"; fi
    activate_service 0 docker
    activate_service 2 ssh
    activate_service 3 tailscaled
    if [[ ${APP_STATUS[1]:-} == OK ]]; then
        if ! run_step 'Verificar Docker Compose Plugin' docker compose version; then
            record 1 FALHOU "Pacote instalado, mas docker compose version falhou; veja $LAST_LOG"
        fi
    fi
    if ((SMOKE_TEST)) && [[ ${APP_STATUS[0]:-} == OK ]]; then
        if ! run_step 'Docker hello-world (timeout 180s)' timeout 180 docker run --rm hello-world; then
            record 0 FALHOU "Pacotes instalados, mas teste hello-world falhou; veja $LAST_LOG"
        fi
    fi
    return 0
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
