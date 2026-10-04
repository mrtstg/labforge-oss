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
umask 077
cp docker-sample.env docker.env
chmod 600 docker.env
```

Измените значения в редакторе, не оставляя пароли из примера.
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
| `KC_BOOTSTRAP_ADMIN_USERNAME`, `KC_BOOTSTRAP_ADMIN_PASSWORD` | Отдельный администратор Keycloak в области Keycloak `master`; новый пароль |
| `POSTGRES_USER`, `POSTGRES_PASSWORD` | Учётные данные PostgreSQL, выбранные **до инициализации** `pgdata` |
| `KC_DB_USERNAME`, `KC_DB_PASSWORD` | Те же значения, что `POSTGRES_USER`, `POSTGRES_PASSWORD` |
| `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS` | Пользователь и пароль, создаваемые RabbitMQ при первом запуске |
| `RABBITMQ_USER`, `RABBITMQ_PASS` | Те же значения, что соответствующие `RABBITMQ_DEFAULT_*`, для клиентов брокера |
| `GRAFANA_ADMIN_PASSWORD` | Новый пароль локального пользователя Grafana `admin` |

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
docker compose --project-name labforge -f deployment/prod.docker-compose.yml config -q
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
umask 077
make fill-keycloak
chmod 600 .clients.json
```

Прочитайте сообщения скрипта: не все ошибки отдельных команд останавливают
Make-цель. Проверьте, что `.clients.json` содержит ровно одну запись с
непустым секретом для каждого из девяти прикладных клиентов, не выводя секреты:

```bash
jq -e '
    . as $clients |
    all(["cluster-manager", "deployment-api", "frontend-service", "kroki-proxy",
         "ln2", "auth-service", "jobservice", "jobservice-api", "websockify"][];
        . as $id |
        [$clients[] | select(.clientId == $id)] |
        length == 1 and
        (.[0].secret | type == "string" and . != "" and . != "null" and . != "<SECRET>")
    )
' .clients.json > /dev/null
```

Проверка должна завершиться с кодом 0. Если секрет отсутствует, равен `null`
или есть дубликат, остановитесь: сначала исправьте клиента в Keycloak.
Проверка JSON не доказывает корректность назначения всех ролей. После
полного запуска дополнительно проверьте роли, служебные учётные записи и настройку сопоставления
`groups` клиента `ln2` в консоли Keycloak.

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
docker compose --project-name labforge -f deployment/prod.docker-compose.yml --profile app config -q
make deploy-prod
docker compose --project-name labforge -f deployment/prod.docker-compose.yml --profile app ps -a
docker exec labforge-nginx nginx -t
docker exec labforge-rabbitmq rabbitmq-diagnostics -q ping
```

Ожидается **20 сервисов** текущего Compose, отсутствие циклических перезапусков,
успешные проверки nginx и RabbitMQ. Большинство сервисов не имеет проверок работоспособности контейнеров:
`running` подтверждает запуск процесса, но не работоспособность приложения.
Проверьте журналы `labforge-auth`, `labforge-cluster`, `labforge-deployment`,
`labforge-jobservice` и `labforge-jobservice-api` на ошибки TLS, БД и брокера.
Секреты из журналов не публикуйте.

С доверенного клиентского компьютера проверьте оба домена:

```bash
curl --fail --silent --show-error https://auth.example.org/realms/ln2/.well-known/openid-configuration > /dev/null
curl --fail --silent --show-error https://labforge.example.org/docs/ > /dev/null
```

Замените `ln2`, если выбрана другая область Keycloak. Для внутреннего CA добавьте
`--cacert ca/ca-crt.pem` для CA, выпущенного через Make, либо путь к своему
набор сертификатов CA; также можно установить корень в системное хранилище.
Проверьте доступ к Keycloak также из прикладных контейнеров: успех запроса
с хоста не доказывает их DNS/маршрут/доверие. Например, из образа сервиса
авторизации с установленными CA:

```bash
docker exec labforge-auth openssl s_client \
    -connect auth.example.org:443 -servername auth.example.org \
    -verify_hostname auth.example.org -verify_return_error \
    -CAfile /etc/ssl/certs/ca-certificates.crt < /dev/null
```

Ожидается успешная проверка цепочки и имени (`Verify return code: 0 (ok)`).
Повторите для сервисов с отдельными CA-настройками и для PVE из
`labforge-cluster`. Ошибки OAuth/TLS и журналы помогут обнаружить различия.
Не обходите TLS ради продолжения.

## 9. Настройка приложения { #configure-application }

Выполните [пост-установочные действия](postinstall.md):

1. Создайте `labforge_admin`, войдите и сразу смените временный пароль.
2. Создайте пользователей, назначьте роли и добавьте участников в группы.
3. Создайте SDN-зону, совпадающую с `DEPLOY_SDN_ZONE`.
4. Зарегистрируйте PVE-узлы с правильными именами, URL и токенами; выполните `check`.
5. Зарегистрируйте [образ ВМ](../usage-guide/image-management.md) и создайте
   [шаблон развертывания](../usage-guide/deployment-templates.md).

Первоначальный администратор Keycloak в `master` не является пользователем Labforge.
Успех `check` подтверждает доступ к API версии, но не все права клонирования,
SDN и консоли. Не переходите к пользовательским стендам без этих настроек.

## 10. Проверка результата { #verify-installation }

Сначала используйте отдельную тестовую группу и небольшой **одноразовый**
стенд на выделенных для проверки ресурсах PVE.

| Проверка | Ожидаемый результат |
|----------|---------------------|
| Вход в интерфейс | Переход в Keycloak и обратно; смена временного пароля; доступные по ролям страницы |
| Область Keycloak | Девять клиентов, роли и служебные учётные записи, сопоставление `groups` у `ln2`; корректные URL перенаправления |
| Развертывание | Задание проходит через API, обработчик задач и RabbitMQ, ВМ создаётся и запускается в нужной сети |
| VNC | Изображение ВМ, ввод, повторное подключение и полноэкранный режим; нет 404 на JS/CSS и ошибок WebSocket |
| Документация | `/docs/` открывается, руководство по сборке и сертификаты присутствуют в навигации |
| Grafana | `/grafana/` открывается; OAuth работает для пользователя с ролью `grafana-viewer`, `grafana-editor` или `grafana-admin` |
| Завершение проверки | Удаляется только созданный одноразовый стенд; ВМ/сети проверки освобождаются |

При ошибке не считайте установку завершённой. Зафиксируйте SHA исходников,
версии инструментов и результат проверок без секретов.

## Изменение конфигурации и ограничения { #configuration-changes }

После изменения `*.env` выполняйте `up -d --force-recreate <service>` с той же
Compose-конфигурацией, именем проекта и профилем `app`. Обычный `docker restart`
не перечитывает файлы окружения. Замена сертификатов или конфигурации nginx требует
[пересборки образа либо копирования через Make](certificates.md#renewal).

Текущий Compose использует Keycloak `start-dev`, широкие разрешения клиентов
и привилегированные контейнеры мониторинга; интерфейс управления RabbitMQ публикуется
на 15672. Это базовый сценарий установки, а не завершённая настройка защиты
для публичной эксплуатации. Ограничьте доступ к интерфейсам управления по
[сетевой матрице](network-access.md). Обновление, резервное копирование и
восстановление существующих данных требуют отдельного плана.

## Решение проблем { #troubleshooting }

| Симптом | Что проверить |
|---------|----------------|
| TLS/OAuth не работает | SAN, срок и цепочку; DNS/доступ к обоим именам из браузеров и контейнеров; CA внутри образов; адрес возврата после входа и область Keycloak |
| Секрет пустой, `null`, `invalid_client` | Девять записей `.clients.json`, вывод `fill-keycloak`, секреты всех восьми файлов окружения; после исправления пересоздать сервисы |
| Ошибка подключения к БД | PostgreSQL готов, БД `keycloak` создана, пары `POSTGRES_*`/`KC_DB_*` совпадают; существующие пароли не меняются через окружение |
| Обработчик задач/API не обрабатывает задания | RabbitMQ готов; пары `RABBITMQ_DEFAULT_*`/`RABBITMQ_*`; журналы обоих jobservice; SDN-зона и доступ PVE |
| Сервис не компилируется после изменений библиотек | Сначала пересобрать `labforge-haskell`, затем сервисы |
| Консоль пустая, JS/CSS 404 или WebSocket не открывается | [Проверка VNC-артефактов](../dev-guide/vnc.md); URL, токен и CA шлюза VNC; `VM.Console`, доступ 8006 и журналы nginx и шлюза VNC |
