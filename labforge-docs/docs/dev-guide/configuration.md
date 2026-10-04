# Конфигурация сервисов

Справочник относится к production Compose и исходникам этой версии. Для
установки начните с [bundle](../install-guide/installer.md) или
[сборки вручную](../install-guide/repository.md); не заменяйте рабочие env
образцами при обновлении.

## Файлы и применение изменений

В корне установки находятся `docker.env` и восемь файлов: `auth.env`,
`cluster.env`, `deployment.env`, `frontend.env`, `kroki.env`, `jobservice.env`,
`jobservice-api.env`, `websockify.env`. Они содержат секреты. Храните их
с ограниченными правами, вне Git, и не присылайте полный вывод Compose config.

Production Compose читает сначала `docker.env`, затем env соответствующего
сервиса: совпадающее значение во втором файле имеет приоритет. Явное
`environment` в Compose/override переопределяет `env_file`. Haskell-приложения
также пытаются загрузить `./.env` из своего рабочего каталога через `LoadEnv`;
Go gateway получает параметры из окружения процесса. Не смешивайте эти способы
без проверки фактической конфигурации контейнера.

`make fill-keycloak` получает данные клиентов в `.clients.json`;
`make fill-envs` заполняет файлы из `*-sample.env`. Обычные существующие
значения сохраняются; четыре поля, если они есть в образце, обновляются:
`KEYCLOAK_CLIENT_SECRET`, `AUTH_KEYCLOAK_SECRET`, `AUTH_CALLBACK_URL`,
`KEYCLOAK_URL`. Защитите `.clients.json` как файл секретов и перед повторным
заполнением сохраните действующую конфигурацию.

После изменения env нужен `compose up -d`/пересоздание соответствующих
контейнеров с [тем же набором override](../admin-guide/operations.md#compose-command).
`restart` не загружает новое окружение. Переменные первоначальной инициализации
PostgreSQL/Keycloak не меняют уже существующие пароли/БД автоматически.

## Общие соединения

Значения в таблицах — **runtime defaults**, если параметр отсутствует, а не
рекомендованные production-секреты. Не используйте пароли из образцов.

| Переменные | Потребитель | Требование / default |
|------------|-------------|----------------------|
| `POSTGRES_HOST`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` | cluster-manager, deployment-api, jobservice-api | Обязательны; пароль — секрет; основной DB образца `labforge` |
| `POSTGRES_PORT` | Те же Haskell-сервисы | Целое; `5432` |
| `REDIS_HOST`, `REDIS_PORT` | auth, deployment, kroki, worker, jobservice-api | Для соединения нужны оба; образец `redis:6379` |
| `RABBITMQ_HOST`, `RABBITMQ_USER`, `RABBITMQ_PASS` | jobservice, jobservice-api | Обязательны; пароль — секрет |
| `RABBITMQ_PORT`, `RABBITMQ_VHOST` | Те же | `5672`, `/`; VHOST отсутствует в sample |
| `KEYCLOAK_CLIENT_ID`, `KEYCLOAK_CLIENT_SECRET` | Прикладные сервисы и gateway | Собственный служебный клиент; секрет обязателен для авторизации |
| `DEBUG` | Haskell-сервисы, читающие этот env | `1` включает debug; sample `0`; jobservice-api включает подробность флагом `-v` |

В некоторых Haskell-сервисах debug выводит **всё окружение**, включая секреты.
Оставляйте `DEBUG=0` и не включайте `-v` jobservice-api для обычного сбора
журналов. Наличие переменной не гарантирует корректность её значения:
`lookupEnvDefault` возвращает default при ошибке числового разбора,
`REDIS_PORT` разбирается через `read` и может завершить процесс при ошибке.
Проверяйте положительные значения портов/лимитов, не полагаясь на fallback.

## Связь сервисов

Для Haskell-соединений `<NAME>_URL` обязателен, `<NAME>_IGNORE_SSL` по умолчанию
`0` (только строка `1` отключает проверку), `<NAME>_TIMEOUT` — секунды,
по умолчанию `30` при отсутствии/ошибке разбора. Используйте положительное
число. Публичные URL включают схему и домен; внутренние адреса соответствуют
hostname в Docker-сети.

| Префикс | Назначение | Потребители |
|---------|------------|-------------|
| `AUTH` | auth-service | cluster, deployment, frontend, kroki, worker, jobservice-api, gateway |
| `CLUSTER` | cluster-manager | deployment, frontend, worker, gateway |
| `DEPLOYMENT` | deployment-api | cluster, frontend, kroki, worker, jobservice-api, gateway |
| `KROKI` | kroki-proxy | frontend |
| `JOBSERVICE` | jobservice-api | deployment, frontend, worker |
| `KEYCLOAK` | Keycloak | auth-service |
| `KROKI_SERVER` | Kroki | kroki-proxy; sample `http://kroki-server:8000` |

Gateway читает URL, но **не читает** Haskell-параметры `*_TIMEOUT` и
`*_IGNORE_SSL`; его timeout фиксирован в коде: 10 секунд.
Универсального `<NAME>_TOKEN` для этих HTTP-соединений нет: сервисы получают
client-credentials токен через auth-service. [Служебные роли](../keycloak/users-role.md)
и [доверие к CA](../install-guide/certificates.md) настраиваются отдельно.

## auth-service

| Переменная | Runtime default / назначение |
|------------|------------------------------|
| `KEYCLOAK_URL` | Обязательный базовый URL Keycloak |
| `KEYCLOAK_REALM` | `ln2`; должен совпадать с созданным realm |
| `KEYCLOAK_CLIENT_ID`, `KEYCLOAK_CLIENT_SECRET` | Служебный клиент auth-service и его секрет |
| `AUTH_KEYCLOAK_CLIENT` | `ln2`; браузерный клиент |
| `AUTH_KEYCLOAK_SECRET` | Обязательный секрет браузерного клиента |
| `AUTH_CALLBACK_URL` | Обязательный внешний `https://домен/api/auth/callback`; разрешён в redirect URI клиента |
| `AUTH_COOKIE_AGE` | `86400` секунд; не продлевает сам JWT; некорректное число может вызвать ошибку `read` |
| `KEYCLOAK_IGNORE_SSL` | Runtime `0`, **sample `1`**; после установки доверенного CA задайте `0` |
| `KEYCLOAK_TIMEOUT` | `30` секунд |

Изменение realm/client/callback требует согласованного изменения Keycloak,
nginx и внешних адресов. Пустые секреты/callback приводят к отказу запуска.

## deployment-api, worker и jobservice-api

| Переменная | Сервис | Runtime / sample | Значение |
|------------|--------|------------------|----------|
| `STAND_VM_LIMIT` | deployment-api | `100` / `100` | Максимум VM в шаблоне |
| `STAND_NETWORK_LIMIT` | deployment-api | `100` / `100` | Максимум сетей в шаблоне |
| `DEPLOY_SDN_ZONE` | jobservice | Обязателен / `default` | Существующая SDN-зона PVE для сетей стендов |
| `THREADS_AMOUNT` | jobservice | `4` / `4` | Число worker threads |
| `CONCURRENT_DEPLOYMENTS` | jobservice | `2` / `2` | Параллелизм развертываний; не квота PVE |
| `TASK_MAX_LIFETIME` | jobservice-api | **`60` / `300`** секунд | Порог без heartbeat для running-задачи |

`TASK_MAX_LIFETIME` не задаёт универсальный timeout всех PVE-операций.
Другие записи очищаются после 600 секунд без обновления; подробности и
последствия [отмены задач](../usage-guide/tasks.md). Настройте параллелизм
по capacity PVE, затем проверьте одноразовое развертывание.

## Go gateway: websockify.env

| Переменная | Требование / runtime default |
|------------|------------------------------|
| `AUTH_URL`, `CLUSTER_URL`, `DEPLOYMENT_URL` | Обязательные абсолютные HTTP(S) URL без query/fragment |
| `KEYCLOAK_CLIENT_ID`, `KEYCLOAK_CLIENT_SECRET` | Обязательный служебный клиент `websockify` |
| `PROXMOX_API_URL` | Обязательный `https://pve.example:8006`, **без `/api2/json`**; только пустой путь или `/` |
| `PROXMOX_API_TOKEN` | Обязательный **полный** заголовок `PVEAPIToken=user@pve!gateway=secret` |
| `PROXMOX_CA_FILE` | Необязательный путь к PEM внутри контейнера; добавляется к системным CA |
| `PROXMOX_INSECURE_SKIP_VERIFY` | Boolean, `false`; ошибка разбора останавливает запуск |
| `VNC_CLIENT_MAX_MESSAGE_BYTES` | `1048576` (1 MiB) — одно сообщение браузера |
| `VNC_PROXMOX_MAX_MESSAGE_BYTES` | `67108864` (64 MiB) — одно сообщение PVE |

Оба message limits — положительные целые не более `268435456` (256 MiB);
пустая строка использует default. CA должен существовать в контейнере и
содержать сертификаты; mount задаётся override. Query/fragment
`PROXMOX_API_URL` код удаляет, поэтому не добавляйте их в конфигурацию.
Здесь формат URL/токена отличается от [CLI](../proxmox-compose/index.md)
и записи узла в [API](api.md).

## docker.env: инфраструктура и установщик

| Переменные | Назначение |
|------------|------------|
| `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`, `PGDATA` | Инициализация PostgreSQL; sample DB `labforge`, путь `/data/postgres` |
| `POSTGRES_HOST` | Адрес БД для приложения (`postgres` в Docker-сети) |
| `POSTGRES_MULTIPLE_DATABASES` | Дополнительные БД init-скрипта; sample `keycloak`; применяется на пустом PGDATA |
| `KC_DB`, `KC_DB_URL`, `KC_DB_USERNAME`, `KC_DB_PASSWORD` | Keycloak SQL backend; sample PostgreSQL DB `keycloak`, credentials основной PostgreSQL-роли |
| `KC_BOOTSTRAP_ADMIN_USERNAME`, `KC_BOOTSTRAP_ADMIN_PASSWORD` | Первоначальный доступ Keycloak; секрет, не ежедневный способ сброса пароля |
| `KEYCLOAK_REALM` | Realm установщика и auth-service |
| `KC_HOSTNAME` | Внешний HTTPS URL Keycloak |
| `FRONTEND_HOSTNAME`, `FRONTEND_DOMAIN` | Внешний URL и доменное имя Labforge для установщика/nginx |
| `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS` | Инициализация учётной записи брокера |
| `RABBITMQ_HOST`, `RABBITMQ_PORT`, `RABBITMQ_USER`, `RABBITMQ_PASS` | Соединение приложений с тем же брокером; пароли должны соответствовать |
| `GRAFANA_ADMIN_PASSWORD` | Первоначальный пароль локального admin Grafana |
| `REDIS_HOST`, `REDIS_PORT` | Адрес Redis для приложения |
| `AUTH_URL`, `CLUSTER_URL`, `DEPLOYMENT_URL`, `KROKI_URL`, `JOBSERVICE_URL` | Внутренние URL сервисов |

TLS/LDAP могут добавлять `KC_*` в override: это параметры установленного
Keycloak, например [truststore LDAP](../admin-guide/identity.md).
Данные инициализации существующей БД меняйте через поддерживаемые операции
соответствующего продукта, с backup; `docker.env` должен затем соответствовать
фактическим данным. Сетевые порты описаны в [требованиях доступа](../install-guide/network-access.md).
