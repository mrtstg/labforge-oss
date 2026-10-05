# Сертификаты и доверие TLS

Эта страница общая для [сборки из репозитория](repository.md) и
[готового установщика](installer.md). Используйте свои DNS-имена в
`FRONTEND_HOSTNAME` и `KC_HOSTNAME` файла `docker.env`. Для внутреннего
лабораторного центра сертификации (CA) сертификаты выпускает **`make build-ca`**; сертификаты
от CA организации также можно использовать.

!!! note "Для внутренних HTTP-соединений сертификаты не нужны"

    Прикладные API в основном Compose общаются по HTTP внутри Docker-сети.
    nginx принимает внешний HTTPS и обращается к контейнерам по HTTP.
    Для этих внутренних соединений не требуется выпускать отдельные
    сертификаты или добавлять CA.

    Сервисы и Grafana обращаются к Keycloak по HTTPS-адресу из `KC_HOSTNAME`
    через nginx, а запросы к PVE используют HTTPS на порту `8006`.
    Доверие сертификатам для этих соединений требуется, даже если все
    сервисы размещены на одном хосте. См.
    [внутренние соединения](network-access.md#internal-connections) и
    [условия сохранения стандартных учётных данных](../dev-guide/configuration.md#installation-credentials).

## Выпуск сертификатов через Make { #private-ca }

После заполнения `docker.env`, из корня установки:

```bash
make build-ca
```

Команда использует `install/ca.sh`, создаёт CA в `ca` и копирует четыре файла
в `deployment/nginx/ssl-prod`. Сертификат `labforge.crt` содержит SAN имени
из `FRONTEND_HOSTNAME`, `keycloak.crt` — из `KC_HOSTNAME`. Порт и путь URL
не входят в SAN; DNS-имена записываются как DNS SAN, IP-адреса — как IP SAN.
Основная инструкция установки использует два DNS-имени.

Новый корень действует 3650 дней, серверные сертификаты — 365 дней;
серверным сертификатам заданы ограничения CA:FALSE и назначение serverAuth.
Существующие CA и корректные приватные ключи сохраняются. Старые сертификаты
без SAN, с другим именем/ключом, неверной цепочкой либо остатком срока менее
семи дней перевыпускаются. Корень не меняется автоматически; при отсутствующем
CA-ключе, несовпадении ключа/сертификата или скором истечении корня команда
завершается ошибкой. Не удаляйте CA ради повторного запуска.

Сохраните `ca/ca-key.pem` в защищённом месте и распространяйте **только**
`ca/ca-crt.pem`. Команда ограничивает доступ к приватным ключам; ключ CA
не нужен nginx. Генерация сама по себе не устанавливает доверие браузеров,
контейнеров или PVE. Для выпуска используйте версию скриптов из этой
инструкции; старый дистрибутив может содержать прежний скрипт без SAN.

## Файлы nginx и сертификаты CA организации { #nginx-certificates }

nginx ожидает следующие имена:

| Файл | Содержимое |
|------|------------|
| `deployment/nginx/ssl-prod/labforge.crt` | Сертификат интерфейса; для CA организации — затем промежуточные сертификаты цепочки |
| `deployment/nginx/ssl-prod/labforge.key` | Соответствующий приватный ключ без парольной фразы |
| `deployment/nginx/ssl-prod/keycloak.crt` | Сертификат Keycloak и, при необходимости, промежуточные сертификаты |
| `deployment/nginx/ssl-prod/keycloak.key` | Соответствующий приватный ключ |

При CA организации получите сертификаты с SAN обоих нужных DNS-имён и
поместите PEM под этими именами. Один сертификат с обоими SAN можно использовать
для обоих сайтов. Не запускайте `make build-ca` поверх этих файлов: команда
копирует сертификаты своего CA. Корень CA обычно не включается в серверную цепочку сертификатов.

```bash
chmod 600 deployment/nginx/ssl-prod/*.key
chmod 644 deployment/nginx/ssl-prod/*.crt
```

Проверьте SAN, срок и соответствие ключей, заменив DNS-имена своими:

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

Для каждого имени SAN должен содержать нужное DNS-имя. `-checkhost`
подтверждает совпадение, `-checkend` — запас срока, `cmp` — соответствие ключа.
Проверка SAN отдельная: один CN не заменяет SAN. Для сертификатов Make
дополнительно проверьте цепочку:

```bash
openssl verify -CAfile ca/ca-crt.pem -purpose sslserver \
    -verify_hostname labforge.example.org deployment/nginx/ssl-prod/labforge.crt
openssl verify -CAfile ca/ca-crt.pem -purpose sslserver \
    -verify_hostname auth.example.org deployment/nginx/ssl-prod/keycloak.crt
```

При CA организации задайте его набор сертификатов CA; для полной цепочки сертификатов может требоваться
`-untrusted` с промежуточными сертификатами. При ошибке остановитесь до входа
пользователей.

## Внутренний CA: доверие клиентов { #private-trust }

Установите `ca/ca-crt.pem` в доверенные корни рабочих станций и браузеров.
Некоторые браузеры имеют отдельное хранилище. Проверьте оба DNS-имени без
обхода предупреждений TLS. Для Debian на сервере диагностики:

```bash
sudo install -m 644 ca/ca-crt.pem /usr/local/share/ca-certificates/labforge-root.crt
sudo update-ca-certificates
```

Это меняет доверие хоста, а не контейнеров. Для HTTPS-запросов Haskell-сервисов
к Keycloak/PVE после сборки или загрузки исходных образов сервисов добавьте
публичные корни CA в производные образы. Если PVE использует другой CA,
добавьте его тоже. Не копируйте приватные ключи в этот контекст сборки.

Этот шаг относится к HTTPS-соединениям с Keycloak/PVE; внутренние
`AUTH_URL`, `CLUSTER_URL`, `DEPLOYMENT_URL`, `KROKI_URL` и `JOBSERVICE_URL`
из `docker.env` используют HTTP и не требуют доверия CA.

Нужен Buildx, но компилировать сервисы повторно не требуется:

```bash
TRUST_BUILD_DIR=$(mktemp -d)
cp ca/ca-crt.pem "$TRUST_BUILD_DIR/labforge-root.crt"
# При отдельном CA Proxmox добавьте его публичный корень:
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
        docker tag "$image:latest" "$image:ca-base"
        docker build --build-arg "BASE_IMAGE=$image:ca-base" \
            -t "$image:latest" "$TRUST_BUILD_DIR"
    done
)
```

Итоговые теги остаются теми, которые использует основной Compose и Make;
`:ca-base` сохраняет исходный образ для сборки. `CMD`/`ENTRYPOINT` наследуются,
включая различающиеся команды запуска/миграций. После новой загрузки/сборки
исходных образов сервисов этот шаг нужно повторить. Для CA организации замените
источник `.crt` его публичным корнем; при публичном Keycloak и частном PVE
добавьте только CA PVE, новый CA Labforge не нужен.

После подготовки доверия в `auth.env` задайте `KEYCLOAK_IGNORE_SSL=0`.

!!! warning "После настройки внутреннего CA перезапустите контейнеры"

    Уже запущенные сервисы не подхватывают новое доверие автоматически.
    После изменения подключённых CA-файлов перезапустите использующие их
    контейнеры: шлюз VNC, Grafana, а при LDAP — Keycloak. При замене файла
    через переименование пересоздайте контейнер: подключение отдельного файла
    может продолжать указывать на прежний файл.

    После сборки образов с добавленным CA, изменения переменных окружения
    или подключений файлов **пересоздайте** соответствующие контейнеры через
    основной Compose с профилем `app` и параметром `--force-recreate`:
    обычный `docker restart` не применяет новый образ или окружение:

    ```bash
    docker compose --project-name labforge -f deployment/prod.docker-compose.yml \
        --profile app up -d --force-recreate
    ```

    Или добавьте в конец команды имя контейнера для пересоздания.

    После копирования серверных
    сертификатов в nginx выполните `nginx -t` и **перезапустите nginx**,
    как описано [ниже](#renewal). Затем проверьте вход и соединения с PVE/LDAP.

### Шлюз и Grafana { #gateway-trust }

`PROXMOX_CA_FILE` в `websockify.env` — путь **в контейнере**, не на хосте.
Для внутреннего PVE CA подготовьте публичный набор сертификатов PEM
`deployment/trust/proxmox-ca.crt`. Для внутреннего Keycloak CA скопируйте
его публичный корень в `deployment/trust/labforge-ca.crt` (при Make это
`ca/ca-crt.pem`).

Добавьте нужные строки **в существующие `volumes` основного файла**
`deployment/prod.docker-compose.yml`, сохранив остальные параметры и подключаемые файлы/каталоги:

| Секция | Дополнительная строка в `volumes` |
|--------|------------------------------|
| `services.websocket` | `- ./trust/proxmox-ca.crt:/run/labforge-ca/proxmox-ca.crt:ro` |
| `services.grafana` | `- ./trust/labforge-ca.crt:/run/labforge-ca/labforge-ca.crt:ro` |

Пути на хосте относительны `deployment`. Создайте файлы до запуска; отсутствующий
файл может превратиться в каталог. Make запускает этот основной Compose-файл.
При публичном CA соответствующие дополнительные подключения файлов и каталогов не нужны.

```dotenv
PROXMOX_CA_FILE=/run/labforge-ca/proxmox-ca.crt
PROXMOX_INSECURE_SKIP_VERIFY=false
```

При публичном сертификате PVE оставьте `PROXMOX_CA_FILE` пустым. Имя в
`PROXMOX_API_URL` должно совпадать с SAN сертификата PVE.
В `deployment/grafana/grafana.ini`, секции `[auth.generic_oauth]`, задайте
`tls_skip_verify_insecure = false`; при внутреннем CA Keycloak также
`tls_client_ca = /run/labforge-ca/labforge-ca.crt`. Настройки описаны в
[документации Grafana Generic OAuth](https://grafana.com/docs/grafana/latest/setup-grafana/configure-access/configure-authentication/generic-oauth/).

## Применение и обновление сертификатов { #renewal }

В сборке из исходников nginx-образ **встраивает конфигурации, сертификаты
и приватные ключи**. Подготовьте их до `make build-nginx-prod`. После изменения
можно пересобрать образ и пересоздать nginx через основной Compose:

```bash
make build-nginx-prod
docker compose --project-name labforge -f deployment/prod.docker-compose.yml \
    --profile app up -d --force-recreate nginx
```

Готовый дистрибутив не содержит исходники MkDocs для такой пересборки.
После `make deploy-prod` примените свои файлы к созданному nginx-контейнеру:

```bash
make copy-nginx-prod
docker exec labforge-nginx nginx -t
docker restart labforge-nginx
```

Проверьте результат **каждого** `docker cp`: текущая Make-цель может скрыть
раннюю ошибку. Только затем проверяйте вход по своим доменам. Копирование
меняет текущий контейнер; **после каждого пересоздания nginx из дистрибутива
повторите `make copy-nginx-prod`, проверку и перезапуск**. Экспорт nginx-образа
содержит приватные ключи и требует защищённого хранения.

Для сертификатов собственного CA повторный `make build-ca` перевыпускает
серверные сертификаты при необходимости; затем примените их способом выше.
Для CA организации используйте его процедуру выпуска. Смена корня требует
обновления доверия во всех клиентах отдельно. После применения проверьте
SAN/срок/цепочку, оба сайта и OAuth-вход.

`curl -k`, `KEYCLOAK_IGNORE_SSL=1` и `PROXMOX_INSECURE_SKIP_VERIFY=true`
могут использоваться для временной диагностики изолированной среды;
они не подтверждают корректность TLS.
