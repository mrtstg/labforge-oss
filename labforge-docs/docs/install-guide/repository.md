# Установка из репозитория

!!! tip "Для обычной установки рекомендуется готовый дистрибутив"

    Загрузите архив со [страницы выпусков GitHub](https://github.com/mrtstg/labforge-oss/releases)
    и используйте [инструкцию установщика](installer.md).
    Эта страница нужна для самостоятельной сборки, например с изменениями кода.

Инструкция описывает **новую установку** на одном сервере Linux x86-64
с двумя DNS-именами, HTTPS и текущим Compose-файлом репозитория.
Она не является инструкцией обновления или восстановления существующей БД.
Перед началом прочитайте [требования](requirements.md) и
[матрицу сетевых доступов](network-access.md).

## 1. Подготовка исходников { #prepare-checkout }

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

Выбор конкретного тега или коммита **не обязателен**: можно продолжить
с версией в клонированной ветке. Если нужна воспроизводимая установка
определённой версии, дополнительно выполните команду, заменив
`<tag-or-commit>` выбранным тегом или SHA:

```bash
git checkout --detach '<tag-or-commit>'
```

В обоих случаях запишите SHA используемой версии:

```bash
git rev-parse HEAD
```

Сохраните SHA установки. Команды далее выполняются из этой директории;
при переключении версии заново проверяйте её примеры и конфигурации.

## 2. Общая конфигурация { #prepare-configuration }

До первого запуска PostgreSQL подготовьте `docker.env`:

```bash
cp docker-sample.env docker.env
chmod 600 docker.env
```

Заполните домены и измените учётные данные согласно условиям ниже.
Для паролей можно использовать `openssl rand -hex 24`: hex-строки совместимы
с текущими скриптами командной оболочки и форматом файлов окружения. Файл читается и Compose, и Bash через
`source`; не используйте пробелы вокруг `=`, команды оболочки или неэкранированные
специальные символы. Сохраните внутренние адреса сервисов и имена БД из образца.

| Параметр | Что установить |
|----------|----------------|
| `KC_HOSTNAME` | `https://auth.example.org`, без завершающего `/` |
| `FRONTEND_HOSTNAME` | `https://labforge.example.org`, без завершающего `/` |
| `FRONTEND_DOMAIN` | `labforge.example.org`, без протокола и пути |
| `KEYCLOAK_REALM` | Область Keycloak приложения; по умолчанию `ln2` |
| `KC_BOOTSTRAP_ADMIN_USERNAME`, `KC_BOOTSTRAP_ADMIN_PASSWORD` | Администратор Keycloak в области Keycloak `master`; имя `admin` можно сохранить, пароль замените |
| `POSTGRES_USER`, `POSTGRES_PASSWORD` | Выберите **до инициализации** `pgdata`; в изолированной учебной установке можно оставить значения из образца |
| `KC_DB_USERNAME`, `KC_DB_PASSWORD` | Те же значения, что `POSTGRES_USER`, `POSTGRES_PASSWORD` |
| `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS` | Значения из образца допустимы только после ограничения доступа к порту управления `15672`; иначе задайте новый пароль |
| `RABBITMQ_USER`, `RABBITMQ_PASS` | Те же значения, что соответствующие `RABBITMQ_DEFAULT_*`, для клиентов брокера |
| `GRAFANA_ADMIN_PASSWORD` | Новый пароль локального пользователя Grafana `admin` |

!!! note "Менять все учётные данные необязательно"

    PostgreSQL работает внутри Docker-сети без публикации порта: в доверенной
    учебной установке можно сохранить `POSTGRES_USER`, `POSTGRES_PASSWORD`
    и совпадающие `KC_DB_USERNAME`, `KC_DB_PASSWORD`. Для RabbitMQ это допустимо
    только после ограничения доступа к опубликованному порту `15672` и проверки
    из разрешённой и посторонней сетей. Пароли администраторов Keycloak и Grafana
    замените до первого запуска. Полные условия и пары параметров описаны
    в [справочнике учётных данных](../dev-guide/configuration.md#installation-credentials).

Два DNS-имени должны указывать на сервер Labforge и работать из браузеров
и контейнеров. Доступ к `auth.example.org:443` понадобится сервисам после
запуска nginx. Браузерный клиент Keycloak `ln2` в скриптах фиксирован;
это отдельный идентификатор клиента, даже если `KEYCLOAK_REALM` имеет другое имя.

!!! warning "Существующие данные"

    Переменные создания пользователей PostgreSQL и RabbitMQ действуют при
    первой инициализации. Изменение `docker.env` не меняет пароль в существующей
    БД или брокере. Если `pgdata` уже содержит данные, остановитесь и используйте
    отдельную процедуру миграции/смены паролей. Не удаляйте данные для продолжения
    этой инструкции.

`docker.env`, `.clients.json` и сгенерированные `*.env` содержат секреты.
Не добавляйте их в Git, отчёты или публичные архивы. Первоначальный пользователь
Keycloak, администратор Labforge и токены Proxmox — разные учётные записи.

## 3. Сертификаты и конфигурация nginx { #prepare-tls }

Прикладные API и nginx обращаются к контейнерам по HTTP внутри Docker-сети;
для этих соединений отдельные сертификаты не нужны. HTTPS используется
для браузеров, запросов сервисов к Keycloak через nginx и соединений с PVE.
См. [схему внутренних соединений](network-access.md#internal-connections).

После выбора DNS-имён в `docker.env` выпустите сертификаты лабораторного CA:

```bash
make build-ca
```

Команда создаёт SAN для обоих имён и копирует PEM в `deployment/nginx/ssl-prod`.
При CA организации вместо этой команды положите его PEM под нужными именами.
Проверьте SAN, цепочку, ключи и срок по [инструкции TLS](certificates.md).
Для внутреннего CA подготовьте доверие браузеров; доверие образов сервисов
добавляется после сборки на шаге 7.

```bash
make replace-nginx
grep -n server_name deployment/nginx/conf.prod/labforge.conf deployment/nginx/conf.prod/keycloak.conf
```

Результат: `server_name` соответствует двум выбранным DNS-именам. Скрипт
меняет конфигурации **на хосте**, не в уже собранном образе. Если остались
чужие имена или проверка сертификата не прошла, не переходите к запуску.

## 4. Минимальный стек и готовность { #minimal-start }

После заполнения `docker.env` проверьте Compose без вывода секретов и
запустите сервисы без профиля `app`:

```bash
make deploy-prod-minimal
docker compose --project-name labforge -f deployment/prod.docker-compose.yml ps -a
```

Минимальный стек содержит **пять сервисов**: `postgresql`, `keycloak`,
`redis`, `loki`, `alloy`. Файлы окружения прикладных сервисов пока не нужны.
Состояние `running` и строка запуска в журнале не гарантируют готовность.
Проверьте PostgreSQL, наличие БД Keycloak и Redis:

```bash
docker exec labforge-db sh -ec 'pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB"; psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d keycloak -c "SELECT 1;"'
docker exec redis redis-cli ping
```

Проверьте HTTP-готовность Keycloak внутри контейнера: внешний HTTPS пока
не работает, потому что nginx ещё не запущен. Проверка использует только
встроенные команды Bash, установка `curl` в Keycloak не нужна:

```bash
docker exec keycloak bash -ec '
    exec 3<>/dev/tcp/127.0.0.1/8080
    printf "GET /realms/master/.well-known/openid-configuration HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n" >&3
    IFS= read -r status <&3
    printf "%s\n" "$status"
    [[ "$status" == *" 200 "* ]]
'
docker exec keycloak bash -ec '
    /opt/keycloak/bin/kcadm.sh config credentials --server http://localhost:8080 \
        --realm master --user "$KC_BOOTSTRAP_ADMIN_USERNAME" \
        --password "$KC_BOOTSTRAP_ADMIN_PASSWORD"
'
```

Ожидаются доступная БД, `SELECT 1`, `PONG`, HTTP 200 и успешная авторизация
первоначальный администратора. При ошибке подождите завершения инициализации и
повторите проверки. Если сервис перезапускается или ошибка сохраняется,
остановитесь и изучите `docker logs --tail 100 keycloak`,
`docker logs --tail 100 labforge-db` и журналы Loki/Alloy. Не запускайте
инициализацию клиентов до готовности Keycloak.

## 5. Клиенты Keycloak и окружение сервисов { #service-environment }

После успешных проверок создайте область Keycloak, роли и клиентов:

```bash
make fill-keycloak
chmod 600 .clients.json
```

Сгенерируйте конфигурации:

```bash
make fill-envs
chmod 600 auth.env cluster.env deployment.env frontend.env kroki.env jobservice.env jobservice-api.env websockify.env
```

Должны существовать **все восемь** файлов:

| Файл | Сервис |
|------|--------|
| `auth.env` | Авторизация и браузерный клиент `ln2` |
| `cluster.env` | Управление узлами |
| `deployment.env` | Управление развертываниями |
| `frontend.env` | Веб-интерфейс |
| `kroki.env` | Прокси диаграмм |
| `jobservice.env` | Обработчик задач заданий |
| `jobservice-api.env` | API заданий |
| `websockify.env` | Шлюз VNC |

Проверка обязательных секретов без их вывода:

```bash
(
    set -eu
    for file in auth.env cluster.env deployment.env frontend.env kroki.env jobservice.env jobservice-api.env websockify.env; do
        test -s "$file"
        grep -q '^KEYCLOAK_CLIENT_SECRET=.' "$file"
        if grep -Eq '^(KEYCLOAK_CLIENT_SECRET|AUTH_KEYCLOAK_SECRET)=(null|<SECRET>)?$' "$file"; then
            printf 'Неверный секрет в %s\n' "$file" >&2
            exit 1
        fi
    done
    grep -q '^AUTH_KEYCLOAK_SECRET=.' auth.env
)
```

В `auth.env` проверьте `KEYCLOAK_URL` (URL Keycloak),
`AUTH_CALLBACK_URL` (`https://labforge.example.org/api/auth/callback`) и
установите `KEYCLOAK_IGNORE_SSL=0` при настроенном доверии. Остановитесь,
если остались `<SECRET>`, `null` или шаблонные URL.

При повторном `make fill-envs` обычные уже записанные значения сохраняются,
а `KEYCLOAK_CLIENT_SECRET`, `AUTH_KEYCLOAK_SECRET`, `AUTH_CALLBACK_URL` и
`KEYCLOAK_URL` заменяются, если параметр есть в образце и скрипт получил
непустое значение. Повторная генерация не сбрасывает SDN-зону или шлюз VNC,
но может изменить секреты и URL; уже запущенные контейнеры нужно пересоздать.

## 6. SDN и шлюз VNC Proxmox { #proxmox-settings }

В `jobservice.env` задайте `DEPLOY_SDN_ZONE` (по умолчанию `default`). Эта
зона должна существовать в PVE до создания первого стенда; порядок создания
описан в [пост-установочных шагах](postinstall.md#sdn-zone).

В `websockify.env` замените примеры на действительные параметры:

| Параметр | Значение |
|----------|----------|
| `PROXMOX_API_URL` | `https://pve.example.org:8006`, без пути `/api2/json` |
| `PROXMOX_API_TOKEN` | Полный заголовок: `PVEAPIToken=user@pve!gateway=secret`; нужны права открытия консоли, включая `VM.Console` |
| `PROXMOX_CA_FILE` | Пусто для публичного CA; для внутреннего — путь **в контейнере** и подключение файла или каталога в основном Compose по [инструкции TLS](certificates.md#gateway-trust) |
| `PROXMOX_INSECURE_SKIP_VERIFY` | `false` |

Токен шлюза VNC отличается по формату от `--token` команды `create-node`,
где префикс `PVEAPIToken=` не передаётся. Создание узла и права для операций
развертывания описаны [отдельно](postinstall.md#add-node).
Не меняйте лимиты VNC-сообщений без необходимости. До продолжения должны
быть выбраны SDN-зона, доступный PVE URL, рабочие токены и доверие TLS.

## 7. Сборка образов { #build-images }

Из корня копия исходников выполняйте цели последовательно, переходя к следующей
только при успешном завершении предыдущей:

```bash
(
    set -eu
    make build-lib-image
    make build-images
    make build-websockify
    make build-nginx-prod
)
```

Сначала собирается `labforge-haskell`, затем семь Haskell-сервисов, шлюз на Go
и nginx с документацией и сертификатами. `make build-images` собирает консоль
перед созданием `frontend-server`; отдельный ручной запуск Yarn не требуется.
[Руководство VNC](../dev-guide/vnc.md) описывает проверку опубликованных JS/CSS
и выпуск дистрибутива. Старый `labforge-haskell` может содержать несовместимые
библиотеки: после изменений общих библиотек пересоберите его первым.

Если используется внутренний CA, **теперь** добавьте публичные корни доверия
в образы сервисов с теми же тегами и необходимые подключения файлов CA в основной Compose
по [инструкции TLS](certificates.md#private-trust). При публичном CA эта
дополнительная сборка не требуется. До полного запуска должны существовать
все собственные образы; при ошибке исправьте сборку, не используйте случайные
старые теги.

## 8. Полный запуск { #full-start }

После заполнения восьми файлов окружения и сборки образов выполните:

```bash
make deploy-prod
docker compose --project-name labforge -f deployment/prod.docker-compose.yml --profile app ps -a
docker exec labforge-nginx nginx -t
```

Ожидается **20 сервисов** текущего Compose, отсутствие циклических перезапусков,
успешные проверки nginx. Большинство сервисов не имеет проверок работоспособности контейнеров:
`running` подтверждает запуск процесса, но не работоспособность приложения.
Проверьте журналы `labforge-auth`, `labforge-cluster`, `labforge-deployment`,
`labforge-jobservice` и `labforge-jobservice-api` на ошибки TLS, БД и брокера.

С доверенного клиентского компьютера проверьте оба домена:

```bash
curl --fail --silent --show-error https://auth.example.org/realms/ln2/.well-known/openid-configuration > /dev/null
curl --fail --silent --show-error https://labforge.example.org/docs/ > /dev/null
```

Замените `ln2`, если выбрана другая область Keycloak. Для внутреннего CA добавьте
`--cacert ca/ca-crt.pem` для CA, выпущенного через Make, либо путь к своему
набор сертификатов CA; также можно установить корень в системное хранилище.


## 9. Настройка приложения { #configure-application }

Выполните [пост-установочные действия](postinstall.md).
