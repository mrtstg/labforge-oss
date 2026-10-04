#!/bin/bash
set -euo pipefail
umask 077
source docker.env

fail() { printf '%s\n' "$*" >&2; exit 1; }

# Идентификатор сертификата — только имя или IP, без порта, пути и скобок IPv6.
url_host() {
    local authority
    [[ "$1" =~ ^https?:// ]] || fail 'Expected an HTTP(S) URL'
    authority=${1#*://}
    authority=${authority%%[/?#]*}
    if [[ "$authority" =~ ^\[([[:xdigit:]:.]+)\](:[0-9]+)?$ ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
    elif [[ "$authority" =~ ^([^:@]+)(:[0-9]+)?$ ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
    else
        fail 'Invalid certificate URL host'
    fi
}

# SAN различает DNS и IP. Проверка имени также исключает подстановку настроек OpenSSL.
san_identity() {
    local host=$1 octet
    local -a octets
    if [[ "$host" == *:* ]]; then
        [[ "$host" =~ ^[[:xdigit:]:.]+$ ]] || fail "Invalid IPv6 identity: $host"
        printf 'IP:%s\n' "$host"
    elif [[ "$host" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        IFS=. read -r -a octets <<< "$host"
        for octet in "${octets[@]}"; do
            (( 10#$octet <= 255 )) || fail "Invalid IPv4 identity: $host"
        done
        printf 'IP:%s\n' "$host"
    else
        local label='[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?'
        [[ ${#host} -le 253 && "$host" =~ ^$label(\.$label)*$ ]] || fail "Invalid DNS identity: $host"
        printf 'DNS:%s\n' "$host"
    fi
}

# Сравниваем публичные ключи без дополнительных файлов; ошибки OpenSSL не скрываются.
keys_match() {
    local certificate_key private_key
    certificate_key=$(openssl x509 -in "$1" -pubkey -noout) || return 1
    private_key=$(openssl pkey -in "$2" -passin pass: -pubout) || return 1
    [[ "$certificate_key" == "$private_key" ]]
}

front_domain=$(url_host "${FRONTEND_HOSTNAME:?FRONTEND_HOSTNAME is required}")
kc_domain=$(url_host "${KC_HOSTNAME:?KC_HOSTNAME is required}")
front_san=$(san_identity "$front_domain")
kc_san=$(san_identity "$kc_domain")
[[ $# -le 1 ]] || fail 'Usage: bash install/ca.sh [additional-DNS-name-or-IP]'
if [[ $# -eq 1 ]]; then
    extra_san=$(san_identity "$1")
    [[ "$1" != labforge && "$1" != keycloak && "$1" != ca-key && "$1" != ca-crt ]] || fail "Reserved certificate filename: $1"
fi

# Новые файлы готовим отдельно. Неудачный выпуск не заменяет действующий сертификат.
mkdir -p ca
chmod 700 ca
cd ca
work_dir=$(mktemp -d .ca-work.XXXXXX)
trap 'rm -rf -- "$work_dir"' EXIT

# Существующий CA сохраняем: его замена потребовала бы обновить доверие всех клиентов.
if [[ ! -f ca-key.pem ]]; then
    [[ ! -e ca-crt.pem ]] || fail 'CA certificate exists without ca-key.pem'
    openssl genrsa -out "$work_dir/ca-key.pem" 2048
    mv "$work_dir/ca-key.pem" ca-key.pem
fi
chmod 600 ca-key.pem
openssl pkey -in ca-key.pem -passin pass: -noout
if [[ ! -f ca-crt.pem ]]; then
    openssl req -new -x509 -sha256 -days 3650 \
        -subj '/C=RU/O=mrtstg Inc./CN=Labforge root CA' \
        -addext 'basicConstraints=critical,CA:TRUE' \
        -addext 'keyUsage=critical,keyCertSign,cRLSign' \
        -key ca-key.pem -out "$work_dir/ca-crt.pem"
    mv "$work_dir/ca-crt.pem" ca-crt.pem
fi
openssl x509 -in ca-crt.pem -noout -checkend 604800
keys_match ca-crt.pem ca-key.pem || fail 'CA key does not match ca-crt.pem'

issue_leaf() {
    local name=$1 host=$2 san=$3 key="$1.key" verify_flag=-verify_hostname san_marker=DNS: subject=$2
    if [[ "$san" == IP:* ]]; then
        verify_flag=-verify_ip
        san_marker='IP Address:'
    fi
    if [[ -f "$key" ]]; then
        openssl pkey -in "$key" -passin pass: -noout
        chmod 600 "$key"
    else
        key="$work_dir/$name.key"
        openssl genrsa -out "$key" 2048
    fi

    # Повторный запуск ничего не меняет, если SAN, цепочка, ключ и запас срока верны.
    # Старые сертификаты только с CN и сертификаты с остатком менее недели перевыпускаем.
    if [[ -f "$name.crt" ]] &&
        openssl x509 -in "$name.crt" -noout -ext subjectAltName 2>/dev/null | grep -q "$san_marker" &&
        openssl x509 -in "$name.crt" -noout -checkend 604800 >/dev/null &&
        openssl verify -CAfile ca-crt.pem -purpose sslserver "$verify_flag" "$host" "$name.crt" >/dev/null 2>&1 &&
        keys_match "$name.crt" "$key"; then
        printf 'Reusing certificate for %s\n' "$host"
        return
    fi

    # CN ограничен 64 символами; полное имя всегда записываем в SAN.
    [[ ${#subject} -le 64 ]] || subject='Labforge server'
    openssl req -new -sha256 -subj "/CN=$subject" -key "$key" -out "$work_dir/$name-req.pem"
    openssl x509 -req -sha256 -days 365 -set_serial "0x$(openssl rand -hex 16)" \
        -in "$work_dir/$name-req.pem" -out "$work_dir/$name.crt" \
        -CA ca-crt.pem -CAkey ca-key.pem -extfile <(printf '%s\n' \
            'basicConstraints=critical,CA:FALSE' \
            'keyUsage=critical,digitalSignature,keyEncipherment' \
            'extendedKeyUsage=serverAuth' "subjectAltName=$san")
    openssl verify -CAfile ca-crt.pem -purpose sslserver "$verify_flag" "$host" "$work_dir/$name.crt"
    [[ "$key" == "$name.key" ]] || mv "$key" "$name.key"
    mv "$work_dir/$name-req.pem" "$name-req.pem"
    mv "$work_dir/$name.crt" "$name.crt"
}

issue_leaf keycloak "$kc_domain" "$kc_san"
issue_leaf labforge "$front_domain" "$front_san"
# Сохраняем прежний необязательный аргумент для выпуска сертификата дополнительного узла.
if [[ $# -eq 1 ]]; then
    issue_leaf "$1" "$1" "$extra_san"
fi
