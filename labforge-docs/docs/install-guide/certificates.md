# Сертификаты и доверие TLS

Эта страница общая для [сборки из репозитория](repository.md) и
[готового установщика](installer.md). Примеры используют
`labforge.example.org`, `auth.example.org` и `pve.example.org`;
замените их своими DNS-именами. Основной сценарий — сертификаты от CA,
которому уже доверяют браузеры и контейнеры. Для внутреннего CA выполните
также [настройку доверия](#private-trust).

## Сертификаты для nginx { #nginx-certificates }

Получите сертификаты для двух DNS-имён. Имена должны присутствовать в
**Subject Alternative Name (SAN)**; одного CN недостаточно. Можно использовать
один сертификат с обоими SAN, скопировав его под оба ожидаемых имени.
Срок действия, цепочку и обновление определяет ваш CA.

Из корня проекта подготовьте каталог:

```bash
umask 077
mkdir -p deployment/nginx/ssl-prod
chmod 700 deployment/nginx/ssl-prod
```

Скопируйте PEM-файлы от CA под следующими именами:

| Файл | Содержимое |
|------|------------|
| `deployment/nginx/ssl-prod/labforge.crt` | Сертификат интерфейса, затем промежуточные сертификаты в порядке цепочки |
| `deployment/nginx/ssl-prod/labforge.key` | Соответствующий приватный ключ без парольной фразы для автоматического запуска nginx |
| `deployment/nginx/ssl-prod/keycloak.crt` | Сертификат Keycloak, затем промежуточные сертификаты |
| `deployment/nginx/ssl-prod/keycloak.key` | Соответствующий приватный ключ |

Серверный fullchain обычно не включает корневой сертификат. Ключ CA
вообще не нужен nginx и должен храниться вне checkout и Docker build context.
После копирования ограничьте доступ:

```bash
chmod 600 deployment/nginx/ssl-prod/*.key
chmod 644 deployment/nginx/ssl-prod/*.crt
```

Проверьте SAN, срок действия и соответствие ключей. Следующий блок рассчитан
на Bash; он не выводит приватные ключи:

```bash
(
    set -eu
    for entry in labforge:labforge.example.org keycloak:auth.example.org; do
        name=${entry%%:*}
        dns=${entry#*:}
        cert="deployment/nginx/ssl-prod/$name.crt"
        key="deployment/nginx/ssl-prod/$name.key"
        openssl x509 -in "$cert" -noout -ext subjectAltName -dates
        openssl x509 -in "$cert" -noout -checkhost "$dns"
        openssl x509 -in "$cert" -noout -checkend 604800
        cmp <(openssl x509 -in "$cert" -pubkey -noout) \
            <(openssl pkey -in "$key" -pubout)
    done
)
```

Для каждого имени SAN должен содержать нужное DNS-имя, `-checkhost` должен
подтвердить совпадение, `-checkend` — запас хотя бы семь суток, `cmp` —
соответствие ключа. `-checkhost` сам по себе может учитывать CN, поэтому
проверка SAN отдельная. При ошибке остановитесь до запуска сервисов.
Проверка цепочки с системным CA bundle на Debian:

```bash
openssl verify -CAfile /etc/ssl/certs/ca-certificates.crt \
    -untrusted deployment/nginx/ssl-prod/labforge.crt \
    -verify_hostname labforge.example.org deployment/nginx/ssl-prod/labforge.crt
openssl verify -CAfile /etc/ssl/certs/ca-certificates.crt \
    -untrusted deployment/nginx/ssl-prod/keycloak.crt \
    -verify_hostname auth.example.org deployment/nginx/ssl-prod/keycloak.crt
```

Для внутреннего CA замените `-CAfile` его доверенным PEM bundle. На другом
дистрибутиве уточните путь системного bundle. Ожидаемый результат — `OK`.

В `auth.env` установите `KEYCLOAK_IGNORE_SSL=0` после генерации окружения.
В `deployment/grafana/grafana.ini`, секции `[auth.generic_oauth]`, установите
`tls_skip_verify_insecure = false`: в текущем образце стоит `true`.
При публичном CA дополнительных CA-монтажей не требуется.

## Внутренний CA: выпуск с SAN { #private-ca }

Если у организации есть CA, используйте его процедуру выпуска. Следующий
пример подходит для отдельной лаборатории. Он создаёт **новый** CA вне
репозитория, два серверных сертификата на 90 дней и не перезаписывает
существующий каталог CA. Сохраните этот каталог для обновления сертификатов;
распространяйте только `rootCA.crt`.

```bash
CERT_WORK_DIR="$HOME/labforge-pki"
(
    set -eu
    umask 077
    mkdir -m 700 "$CERT_WORK_DIR"
    openssl req -x509 -newkey rsa:3072 -nodes -sha256 -days 3650 \
        -keyout "$CERT_WORK_DIR/rootCA.key" -out "$CERT_WORK_DIR/rootCA.crt" \
        -subj '/CN=Labforge laboratory root CA' \
        -addext 'basicConstraints=critical,CA:TRUE' \
        -addext 'keyUsage=critical,keyCertSign,cRLSign'
    for entry in labforge:labforge.example.org keycloak:auth.example.org; do
        name=${entry%%:*}
        dns=${entry#*:}
        openssl req -new -newkey rsa:2048 -nodes -sha256 \
            -keyout "$CERT_WORK_DIR/$name.key" -out "$CERT_WORK_DIR/$name.csr" \
            -subj "/CN=$dns"
        cat > "$CERT_WORK_DIR/$name.ext" <<EOF
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:$dns
EOF
        openssl x509 -req -sha256 -days 90 \
            -in "$CERT_WORK_DIR/$name.csr" \
            -CA "$CERT_WORK_DIR/rootCA.crt" -CAkey "$CERT_WORK_DIR/rootCA.key" \
            -set_serial "0x$(openssl rand -hex 16)" \
            -extfile "$CERT_WORK_DIR/$name.ext" -out "$CERT_WORK_DIR/$name.crt"
        openssl verify -CAfile "$CERT_WORK_DIR/rootCA.crt" \
            -verify_hostname "$dns" "$CERT_WORK_DIR/$name.crt"
        cp "$CERT_WORK_DIR/$name.crt" "deployment/nginx/ssl-prod/$name.crt"
        cp "$CERT_WORK_DIR/$name.key" "deployment/nginx/ssl-prod/$name.key"
    done
)
```

Затем выполните проверки и установите права из предыдущего раздела. Здесь
корневой CA подписывает сертификаты напрямую, поэтому серверный `.crt`
содержит только leaf. При использовании промежуточного CA нужен fullchain.

!!! warning "Существующая цель make build-ca"

    `make build-ca` использует `install/ca.sh`: сертификаты не содержат SAN,
    срок действия составляет 365000 дней, а имеющиеся файлы могут повторно
    использоваться без проверки. Эта цель не подходит как основной способ
    выпуска сертификатов для современных браузеров. Используйте CA организации
    или приведённый выше пример с SAN.

## Внутренний CA: доверие клиентов { #private-trust }

Установите корень CA в доверенные корневые сертификаты рабочих станций
пользователей и браузеров. Некоторые браузеры используют собственное
хранилище: проверьте оба DNS-имени без обхода предупреждений TLS.
Для Debian на сервере диагностики:

```bash
sudo install -m 644 "$CERT_WORK_DIR/rootCA.crt" /usr/local/share/ca-certificates/labforge-root.crt
sudo update-ca-certificates
```

Это меняет доверие **на хосте**, а не внутри Docker-контейнеров.
Для HTTPS-запросов Haskell-сервисов к Keycloak/PVE дополнительно создайте
производные runtime-образы с корнями CA. Если CA Proxmox другой, включите
его публичный корень тоже. Не копируйте серверные ключи или ключ CA в этот
build context.

После сборки или загрузки всех исходных образов проверьте наличие Buildx
(`docker buildx version`). Производная сборка добавляет только CA, без
компиляции сервисов; Node.js/Yarn не нужны. Создайте временный контекст
и скопируйте в него только публичные CA-сертификаты в PEM, по одному на `.crt`:

```bash
TRUST_BUILD_DIR=$(mktemp -d)
cp "$CERT_WORK_DIR/rootCA.crt" "$TRUST_BUILD_DIR/labforge-root.crt"
# При отдельном CA Proxmox добавьте его корень:
# cp /path/to/proxmox-root.crt "$TRUST_BUILD_DIR/proxmox-root.crt"
cat > "$TRUST_BUILD_DIR/Dockerfile" <<'EOF'
ARG BASE_IMAGE
FROM ${BASE_IMAGE}
COPY *.crt /usr/local/share/ca-certificates/
RUN update-ca-certificates
EOF
(
    set -eu
    for image in auth-service cluster-manager deployment-api frontend-server kroki-proxy jobservice jobservice-api; do
        docker build --build-arg "BASE_IMAGE=$image:latest" \
            -t "$image:trusted" "$TRUST_BUILD_DIR"
    done
)
```

Если Keycloak имеет публичный сертификат, а внутренний CA используется
только PVE, вместо копирования `$CERT_WORK_DIR/rootCA.crt` скопируйте
корень PVE в контекст; выпускать новый CA Labforge в этом случае не требуется.

Эти образы наследуют `CMD` и `ENTRYPOINT` каждого сервиса. Не заменяйте их
общей командой: команды запуска сервисов различаются, некоторые выполняют
миграции. После новой сборки/загрузки базовых runtime-образов повторите
сборку `:trusted`. `KEYCLOAK_IGNORE_SSL=0` должен оставаться в `auth.env`.

### Gateway и Grafana { #gateway-trust }

`PROXMOX_CA_FILE` в `websockify.env` — путь **в контейнере**, а не на хосте.
При внутреннем CA PVE скопируйте его доверенный PEM bundle в
`deployment/trust/proxmox-ca.crt` и подключите read-only. Имя PVE в
`PROXMOX_API_URL` должно совпадать с SAN его сертификата.
Если PVE имеет публично доверенный сертификат, оставьте `PROXMOX_CA_FILE`
пустым и удалите соответствующий mount из примера.

```dotenv
PROXMOX_CA_FILE=/run/labforge-ca/proxmox-ca.crt
PROXMOX_INSECURE_SKIP_VERIFY=false
```

Для Grafana подключите корень CA Keycloak через `tls_client_ca` и включите
верификацию. Назначение этих параметров описано в
[документации Grafana Generic OAuth](https://grafana.com/docs/grafana/latest/setup-grafana/configure-access/configure-authentication/generic-oauth/).

### Compose override { #compose-override }

Создайте `deployment/trust` и поместите туда **только публичные** CA bundle
`labforge-ca.crt` (для Keycloak) и `proxmox-ca.crt` (для PVE). Затем создайте
локальный файл `deployment/tls.override.yml` по образцу ниже. Это пример
для обоих внутренних CA; удалите ненужные части, если один CA публичный.
Если только PVE использует внутренний CA, Haskell-образы всё равно должны
доверять ему, а Grafana не требует mount CA Keycloak.

```yaml
services:
  auth-service:
    image: auth-service:trusted
  cluster-manager:
    image: cluster-manager:trusted
  deployment-api:
    image: deployment-api:trusted
  frontend:
    image: frontend-server:trusted
  kroki-proxy:
    image: kroki-proxy:trusted
  jobservice:
    image: jobservice:trusted
  jobservice-api:
    image: jobservice-api:trusted
  websocket:
    volumes:
      - ./trust/proxmox-ca.crt:/run/labforge-ca/proxmox-ca.crt:ro
  grafana:
    environment:
      GF_AUTH_GENERIC_OAUTH_TLS_SKIP_VERIFY_INSECURE: "false"
      GF_AUTH_GENERIC_OAUTH_TLS_CLIENT_CA: /run/labforge-ca/labforge-ca.crt
    volumes:
      - ./trust/labforge-ca.crt:/run/labforge-ca/labforge-ca.crt:ro
  nginx:
    volumes:
      - ./nginx/ssl-prod:/etc/nginx/ssl:ro
      - ./nginx/conf.prod:/etc/nginx/conf.d:ro
```

Пути override разрешаются относительно **первого** Compose-файла, то есть
каталога `deployment`, поэтому используются `./trust` и `./nginx`.
Предварительно создайте все файлы mounts; при отсутствии файла Docker может
создать каталог вместо него. nginx mounts также позволяют готовому установщику
использовать ваши сертификаты и домены с первого запуска.

После заполнения всех env-файлов проверьте и запускайте **обе** конфигурации
в указанном порядке:

```bash
docker compose --project-name labforge \
    -f deployment/prod.docker-compose.yml -f deployment/tls.override.yml \
    --profile app config -q
docker compose --project-name labforge \
    -f deployment/prod.docker-compose.yml -f deployment/tls.override.yml \
    --profile app up -d
docker compose --project-name labforge \
    -f deployment/prod.docker-compose.yml -f deployment/tls.override.yml \
    --profile app ps -a
```

**Make-цели не подхватывают этот override автоматически.** Для всех последующих
`up`, `ps`, `logs` и пересозданий используйте оба `-f` и тот же project name
`labforge`. Не выполняйте `make deploy-prod` после запуска с override:
он применит только основной файл. При read-only mounts nginx не используйте
`make copy-nginx-prod`; изменяйте файлы на хосте и перезагружайте nginx.

## Обновление сертификатов { #renewal }

В обычной сборке из исходников Dockerfile nginx **встраивает конфигурации,
сертификаты и приватные ключи в образ**. После их замены на хосте выполните
`make build-nginx-prod`, затем пересоздайте nginx через используемую Compose
конфигурацию (`up -d --force-recreate nginx`). Экспортированные образы nginx
содержат ключи и требуют защищённого хранения.

Для готового установщика без mounts применима процедура копирования в
работающий контейнер:

```bash
make copy-nginx-prod
docker exec labforge-nginx nginx -t
docker restart labforge-nginx
```

Проверьте сообщения **каждого** `docker cp`: цикл Make-цели может скрыть
раннюю ошибку. Копирование меняет только текущий контейнер; после пересоздания
из исходного образа нужны повторное копирование или постоянные mounts.

При mounts из override замените PEM-файлы на хосте, выполните `nginx -t` и
`docker restart labforge-nginx`. Образ пересобирать ради сертификатов не нужно.
Смена корня CA дополнительно требует обновления доверия браузеров, сервисных
образов и mounted bundles. После обновления проверьте оба сайта и вход OAuth.

`curl -k`, `KEYCLOAK_IGNORE_SSL=1`, `PROXMOX_INSECURE_SKIP_VERIFY=true` и
`--ignore-ssl` допустимы только как временная диагностика на изолированном
стенде. Они не подтверждают корректность TLS и не заменяют настройку доверия.
