# Установка из репозитория

Инструкция описывает **новую установку** на одном сервере Linux x86-64
с двумя DNS-именами, HTTPS и текущим Compose-файлом репозитория.
Она не является инструкцией обновления или восстановления существующей БД.
Перед началом прочитайте [требования](requirements.md) и
[матрицу сетевых доступов](network-access.md).

## Подготовка исходников { #prepare-checkout }

Проверьте инструменты на хосте:

```bash
git --version
bash --version
make --version
jq --version
openssl version
docker version
docker compose version
docker buildx version
node --version
yarn --version
```

Ожидается доступ к Docker, Compose 2.34+ и Yarn Classic **1.22.22**.
Node.js/Yarn нужны на хосте для консоли; Haskell, Go и документация
собираются внутри Docker. Остановитесь, если инструмент отсутствует,
нет доступа к Docker или недостаточно места под сборочные слои.

Склонируйте репозиторий и перейдите в его директорию:

```bash
git clone https://github.com/mrtstg/labforge-oss.git
cd labforge-oss
```

Выбор конкретного тега или commit **не обязателен**: можно продолжить
с версией в клонированной ветке. Если нужна воспроизводимая установка
определённой версии, дополнительно выполните команду, заменив
`<tag-or-commit>` выбранным тегом или SHA:

```bash
git checkout --detach <tag-or-commit>
```

В обоих случаях запишите SHA используемой версии:

```bash
git rev-parse HEAD
```

Сохраните SHA установки. Команды далее выполняются из этой директории;
при переключении версии заново проверяйте её примеры и конфигурации.

## Общая конфигурация { #prepare-configuration }

До первого запуска PostgreSQL подготовьте `docker.env`:

```bash
umask 077
cp docker-sample.env docker.env
chmod 600 docker.env
```

Измените значения в редакторе, не оставляя пароли из примера.
Для паролей можно использовать `openssl rand -hex 24`: hex-строки совместимы
с текущими shell-скриптами и dotenv. Файл читается и Compose, и Bash через
`source`; не используйте пробелы вокруг `=`, shell-команды или неэкранированные
специальные символы. Сохраните внутренние адреса сервисов и имена БД из образца.

| Параметр | Что установить |
|----------|----------------|
| `KC_HOSTNAME` | `https://auth.example.org`, без завершающего `/` |
| `FRONTEND_HOSTNAME` | `https://labforge.example.org`, без завершающего `/` |
| `FRONTEND_DOMAIN` | `labforge.example.org`, без протокола и пути |
| `KEYCLOAK_REALM` | Realm приложения; по умолчанию `ln2` |
| `KC_BOOTSTRAP_ADMIN_USERNAME`, `KC_BOOTSTRAP_ADMIN_PASSWORD` | Отдельный администратор Keycloak в realm `master`; новый пароль |
| `POSTGRES_USER`, `POSTGRES_PASSWORD` | Учётные данные PostgreSQL, выбранные **до инициализации** `pgdata` |
| `KC_DB_USERNAME`, `KC_DB_PASSWORD` | Те же значения, что `POSTGRES_USER`, `POSTGRES_PASSWORD` |
| `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS` | Пользователь и пароль, создаваемые RabbitMQ при первом запуске |
| `RABBITMQ_USER`, `RABBITMQ_PASS` | Те же значения, что соответствующие `RABBITMQ_DEFAULT_*`, для клиентов брокера |
| `GRAFANA_ADMIN_PASSWORD` | Новый пароль локального пользователя Grafana `admin` |

Два DNS-имени должны указывать на сервер Labforge и работать из браузеров
и контейнеров. Доступ к `auth.example.org:443` понадобится сервисам после
запуска nginx. Браузерный клиент Keycloak `ln2` в скриптах фиксирован;
это отдельный client ID, даже если `KEYCLOAK_REALM` имеет другое имя.

!!! warning "Существующие данные"

    Переменные создания пользователей PostgreSQL и RabbitMQ действуют при
    первой инициализации. Изменение `docker.env` не меняет пароль в существующей
    БД или брокере. Если `pgdata` уже содержит данные, остановитесь и используйте
    отдельную процедуру миграции/смены паролей. Не удаляйте данные для продолжения
    этой инструкции.

`docker.env`, `.clients.json` и сгенерированные `*.env` содержат секреты.
Не добавляйте их в Git, отчёты или публичные архивы. Bootstrap-пользователь
Keycloak, администратор Labforge и токены Proxmox — разные учётные записи.

После замены параметров, потребуется изменить конфигурации под домены и
развернуть стартовый набор сервисов, в который входит база данных и Keycloak

```bash
make replace-nginx
make deploy-prod-minimal
```

В случае успешного запуска контейнеров, запустите генерацию ролей и данных клиентов:

```bash
make fill-keycloak
```

В случае успеха, будет создан файл `.clients.json`. Дальше, нужно вставить данные
в конфигурации каждого сервиса:

```bash
make fill-envs
```

Должны будут создасться следующие файлы:

- `auth.env`
- `cluster.env`
- `deployment.env`
- `frontend.env`
- `kroki.env`
- `jobservice.env`
- `jobservice-api.env`
- `websockify.env`

Ограничьте доступ к файлам:

```bash
chmod 600 .clients.json auth.env cluster.env deployment.env frontend.env kroki.env jobservice.env jobservice-api.env websockify.env
```

При повторном `make fill-envs` обычные уже записанные значения сохраняются,
а `KEYCLOAK_CLIENT_SECRET`, `AUTH_KEYCLOAK_SECRET`, `AUTH_CALLBACK_URL` и
`KEYCLOAK_URL` заменяются, если соответствующие параметры есть в образце
и скрипт получил непустое значение. Поэтому повторная генерация не сбрасывает
SDN-зону или настройки gateway, но меняет секреты/URL авторизации. Проверяйте
результат: код завершения всей Make-цели не гарантирует успех каждого скрипта.

Далее, запустите сборку образов: 

```bash
make build-lib-image && make build-images && make build-websockify
```

После, потребуется поместить сертификаты на указанные Вами ранее имена в директорию `deployment/nginx/ssl-prod`:

1. `labforge.crt`, `labforge.key` - сертификаты на CN домена интерфейса платформы (например, `labforge.mrtstg.local`)
2. `keycloak.crt`, `keycloak.key` - сертификаты на CN домена системы авторизации Keycloak (например, `auth.mrtstg.local`)


При отсутствии собственного CA, возможно сгенерировать самоподписанный CA при помощи системного openssl и выпустить
сертификаты для nginx:

```bash
make build-ca
```

Далее, потребуется собрать образ nginx:

```bash
make build-nginx-prod
```

И запустить все сервисы:

```bash
make deploy-prod
```

Проверьте доступы к выбранным доменам. Установка завершена, теперь требуется [настроить систему](./postinstall.md).
