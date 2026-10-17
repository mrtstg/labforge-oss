# Конфигурация сервисов

Справочник относится к Compose для эксплуатации и исходникам этой версии. Для
установки начните с [готового дистрибутива](../install-guide/installer.md) или
[сборки вручную](../install-guide/repository.md); не заменяйте рабочие файлы окружения
образцами при обновлении.

## Файлы и применение изменений

В корне установки находятся `docker.env` и восемь файлов: `auth.env`,
`cluster.env`, `deployment.env`, `frontend.env`, `kroki.env`, `jobservice.env`,
`jobservice-api.env`, `websockify.env`. Они содержат секреты.

Compose для эксплуатации читает сначала `docker.env`, затем файл окружения соответствующего
сервиса: совпадающее значение во втором файле имеет приоритет. Явное
`environment` в основном Compose переопределяет `env_file`. Haskell-приложения
также пытаются загрузить `./.env` из своего рабочего каталога через `LoadEnv`;
шлюз на Go получает параметры из окружения процесса. Не смешивайте эти способы
без проверки фактической конфигурации контейнера.

`make fill-keycloak` получает данные клиентов в `.clients.json`;
`make fill-envs` заполняет файлы из `*-sample.env`. Обычные существующие
значения сохраняются; четыре поля, если они есть в образце, обновляются:
`KEYCLOAK_CLIENT_SECRET`, `AUTH_KEYCLOAK_SECRET`, `AUTH_CALLBACK_URL`,
`KEYCLOAK_URL`. Защитите `.clients.json` как файл секретов и перед повторным
заполнением сохраните действующую конфигурацию.

После изменения окружения нужен перезапуск при помощи команд `make destroy-prod`/`make deploy-prod`.
Переменные первоначальной инициализации PostgreSQL/Keycloak не меняют уже существующие пароли/БД автоматически.

## Учётные данные при установке { #installation-credentials }

В изолированной учебной установке часть учётных данных из `docker-sample.env`
можно оставить без изменений. Основной Compose не публикует порт PostgreSQL
`5432` и порт AMQP RabbitMQ `5672` на хосте. Это предполагает доверенный хост,
доверенные контейнеры в сети установки и отсутствие прямого доступа к этим
портам извне. Docker-сеть сама по себе не шифрует трафик.

| Параметры | Можно ли оставить значения из образца |
|-----------|--------------------------------------|
| `POSTGRES_USER`, `KC_DB_USERNAME` | Да; значения должны совпадать |
| `POSTGRES_PASSWORD`, `KC_DB_PASSWORD` | Да, при описанной изоляции; значения должны совпадать |
| `RABBITMQ_DEFAULT_USER`, `RABBITMQ_USER`, `RABBITMQ_DEFAULT_PASS`, `RABBITMQ_PASS` | Только после ограничения доступа к порту управления `15672` доверенной административной сетью; пары имён и паролей должны совпадать |
| `KC_BOOTSTRAP_ADMIN_USERNAME` | Можно оставить `admin` |
| `KC_BOOTSTRAP_ADMIN_PASSWORD`, `GRAFANA_ADMIN_PASSWORD` | Замените до первого запуска: административные интерфейсы доступны через nginx |

!!! note "Для RabbitMQ нужно отдельно ограничить доступ"

    Текущий Compose публикует интерфейс управления `15672` на хосте.
    До сохранения стандартных учётных данных проверьте, что он доступен
    из разрешённой административной сети и недоступен из остальных сетей.
    Если это условие не выполнено, задайте новый пароль. См.
    [сетевые доступы](../install-guide/network-access.md#rabbitmq-management).

Секреты клиентов Keycloak создаёт `make fill-keycloak`, затем `make fill-envs`
записывает их в файлы сервисов. Они должны быть действующими, без `<SECRET>`,
пустых значений или `null`. Для Proxmox нужен собственный действующий токен;
значение из примера не подходит. Локальное имя администратора Grafana `admin`
можно сохранить, но его пароль нужно заменить.

Эти правила относятся к новой установке. Редактирование `docker.env`
не меняет уже созданные учётные записи PostgreSQL или RabbitMQ:
при смене пароля измените его в самом сервисе и согласуйте файлы клиентов.

## Общие соединения

Значения в таблицах — **значения по умолчанию при запуске**, если параметр отсутствует, а не
рекомендованные секреты рабочей системы. Для учётных данных образца действуют
[правила установки](#installation-credentials).

| Переменные | Потребитель | Требование / значение по умолчанию |
|------------|-------------|----------------------|
| `POSTGRES_HOST`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` | cluster-manager, deployment-api, jobservice-api | Обязательны; пароль — секрет; основная БД образца `labforge` |
| `POSTGRES_PORT` | Те же Haskell-сервисы | Целое; `5432` |
| `REDIS_HOST`, `REDIS_PORT` | auth, deployment, kroki, обработчик задач, jobservice-api | Для соединения нужны оба; образец `redis:6379` |
| `RABBITMQ_HOST`, `RABBITMQ_USER`, `RABBITMQ_PASS` | jobservice, jobservice-api | Обязательны; пароль — секрет |
| `RABBITMQ_PORT`, `RABBITMQ_VHOST` | Те же | `5672`, `/`; VHOST отсутствует в образце |
| `KEYCLOAK_CLIENT_ID`, `KEYCLOAK_CLIENT_SECRET` | Прикладные сервисы и шлюз VNC | Собственный служебный клиент; секрет обязателен для авторизации |
| `DEBUG` | Haskell-сервисы, читающие эти переменные окружения | `1` включает отладочный режим; в образце `0`; |

В некоторых Haskell-сервисах отладочный режим выводит **всё окружение**, включая секреты.
Оставляйте `DEBUG=0` для обычного сбора
журналов. Наличие переменной не гарантирует корректность её значения:
`lookupEnvDefault` возвращает значение по умолчанию при ошибке числового разбора,
`REDIS_PORT` разбирается через `read` и может завершить процесс при ошибке.
Проверяйте положительные значения портов/лимитов, не полагаясь на резервное значение.

## Связь сервисов

В основном Compose прикладные API обращаются друг к другу по **HTTP внутри
Docker-сети**, например `AUTH_URL=http://auth:8000` и
`DEPLOYMENT_URL=http://deployment:8000`. Эти соединения не используют TLS;
служебные токены и проверки прав сохраняются. nginx также передаёт запросы
контейнерам по HTTP, завершая внешний HTTPS на себе.

`KEYCLOAK_URL` и адреса OAuth Grafana используют HTTPS-адрес из `KC_HOSTNAME`
через nginx; запросам к PVE также нужен HTTPS на порту `8006`. Для этих
соединений требуется доверие сертификатам. PostgreSQL, Redis и RabbitMQ
используют свои протоколы; доставка задач через RabbitMQ идёт по AMQP,
а не HTTP. Подробности — в [сетевых доступах](../install-guide/network-access.md#internal-connections).

Для Haskell-соединений `<NAME>_URL` обязателен, `<NAME>_IGNORE_SSL` по умолчанию
`0` (только строка `1` отключает проверку), `<NAME>_TIMEOUT` — секунды,
по умолчанию `30` при отсутствии/ошибке разбора. Используйте положительное
число. Публичные URL включают схему и домен; внутренние адреса соответствуют
именам узлов в Docker-сети.

| Префикс | Назначение | Потребители |
|---------|------------|-------------|
| `AUTH` | auth-service | cluster, deployment, веб-интерфейс, kroki, обработчик задач, jobservice-api, шлюз VNC |
| `CLUSTER` | cluster-manager | deployment, веб-интерфейс, обработчик задач, шлюз VNC |
| `DEPLOYMENT` | deployment-api | cluster, веб-интерфейс, kroki, обработчик задач, jobservice-api, шлюз VNC |
| `KROKI` | kroki-proxy | веб-интерфейс |
| `JOBSERVICE` | jobservice-api | deployment, веб-интерфейс, обработчик задач |
| `KEYCLOAK` | Keycloak | auth-service |
| `KROKI_SERVER` | Kroki | kroki-proxy; образец `http://kroki-server:8000` |

Шлюз читает URL, но **не читает** Haskell-параметры `*_TIMEOUT` и
`*_IGNORE_SSL`; время ожидания ответа фиксировано в коде: 10 секунд.

## auth-service


| Переменная | Значение по умолчанию при запуске / назначение |
|------------|------------------------------|
| `KEYCLOAK_URL` | Обязательный базовый URL Keycloak |
| `KEYCLOAK_REALM` | `ln2`; должен совпадать с созданной областью Keycloak |
| `KEYCLOAK_CLIENT_ID`, `KEYCLOAK_CLIENT_SECRET` | Служебный клиент auth-service и его секрет |
| `AUTH_KEYCLOAK_CLIENT` | `ln2`; браузерный клиент |
| `AUTH_KEYCLOAK_SECRET` | Обязательный секрет браузерного клиента |
| `AUTH_CALLBACK_URL` | Обязательный внешний `https://домен/api/auth/callback`; разрешён в URI перенаправления клиента |
| `AUTH_COOKIE_AGE` | `86400` секунд; не продлевает сам JWT; некорректное число может вызвать ошибку `read` |
| `KEYCLOAK_IGNORE_SSL` | По умолчанию `0`, **в образце `1`**; после установки доверенного CA задайте `0` |
| `KEYCLOAK_TIMEOUT` | `30` секунд |

Изменение области Keycloak, клиента или адреса возврата после входа требует согласованного изменения Keycloak,
nginx и внешних адресов. Пустые секреты или адрес возврата после входа приводят к отказу запуска.

Файлы `*-sample.env` в корне проекта содержат образцы конфигурации. Утилита `make fill-envs` создаёт из них рабочие файлы
(например, `auth.env`, `cluster.env`, `deployment.env`, `frontend.env`, `kroki.env`, `jobservice.env`, `jobservice-api.env`),
подставляя данные клиентов из `.clients.json` (генерируется опцией `make fill-keycloak`).

## Таймауты фоновых задач

| Параметр | Где задаётся | Единица | Значение по умолчанию |
|---|---|---|---|
| `TASK_EXECUTION_TIMEOUT` | `jobservice.env` | секунды исполнения после допуска | `3600` (1 час) |
| `TASK_RETRY_DELAY` | `jobservice.env` | секунды до повторной доставки занятой задачи | `5` |
| `consumer_timeout` | `deployment/rabbitmq/rabbitmq.conf` | миллисекунды | `7200000` (2 часа в конфигурации проекта) |
| `TASK_MAX_LIFETIME` | `jobservice-api.env` | секунды без heartbeat | `60` в коде, `300` в образце |

Лимит исполнения включает паузы VM и начинается после получения блокировок и свободного места.
Ожидание в очереди отложенного повтора не расходует этот лимит. Время отсутствия heartbeat — отдельный лимит;
оно не ограничивает продолжительность активно работающей задачи. `consumer_timeout` должен превышать
`TASK_EXECUTION_TIMEOUT * 1000` с запасом на завершение и запись результата.
`TASK_EXECUTION_TIMEOUT`, `TASK_RETRY_DELAY`, `THREADS_AMOUNT` и `CONCURRENT_DEPLOYMENTS` должны быть положительными целыми числами;
некорректная настройка останавливает запуск jobservice. Максимальное `THREADS_AMOUNT` — 65535.

Примеры увеличения времени и команды перезапуска сервисов приведены в
[пост-установочном руководстве](../install-guide/postinstall.md#jobservice-rabbitmq).

## deployment-api, обработчик задач и jobservice-api { #deployment-api-worker-jobservice-api }

| Переменная | Сервис | По умолчанию / в образце | Значение |
|------------|--------|------------------|----------|
| `STAND_VM_LIMIT` | deployment-api | `100` / `100` | Максимум ВМ в шаблоне |
| `STAND_NETWORK_LIMIT` | deployment-api | `100` / `100` | Максимум сетей в шаблоне |
| `DEPLOY_SDN_ZONE` | jobservice | Обязателен / `default` | Существующая SDN-зона PVE для сетей стендов |
| `THREADS_AMOUNT` | jobservice | `4` / `4` | Число потоков обработки задач |
| `CONCURRENT_DEPLOYMENTS` | jobservice | `2` / `2` | Параллелизм развертываний; не квота PVE |
| `TASK_MAX_LIFETIME` | jobservice-api | **`60` / `300`** секунд | Порог без сигнала активности для задачи в состоянии `running` |

`TASK_MAX_LIFETIME` не задаёт универсальное время ожидания всех PVE-операций.
Другие записи очищаются после 600 секунд без обновления; подробности и
последствия [отмены задач](../usage-guide/tasks.md). Настройте параллелизм
с учётом доступных ресурсов PVE, затем проверьте одноразовое развертывание.

## Шлюз на Go: websockify.env { #go-gateway-websockifyenv }

| Переменная | Требование / значение по умолчанию при запуске |
|------------|------------------------------|
| `AUTH_URL`, `CLUSTER_URL`, `DEPLOYMENT_URL` | Обязательные абсолютные HTTP(S) URL без параметров запроса/фрагмента |
| `KEYCLOAK_CLIENT_ID`, `KEYCLOAK_CLIENT_SECRET` | Обязательный служебный клиент `websockify` |
| `PROXMOX_API_URL` | Обязательный `https://pve.example:8006`, **без `/api2/json`**; только пустой путь или `/` |
| `PROXMOX_API_TOKEN` | Обязательный **полный** заголовок `PVEAPIToken=user@pve!gateway=secret` |
| `PROXMOX_CA_FILE` | Необязательный путь к PEM внутри контейнера; добавляется к системным CA |
| `PROXMOX_INSECURE_SKIP_VERIFY` | Логическое значение, `false`; ошибка разбора останавливает запуск |
| `VNC_CLIENT_MAX_MESSAGE_BYTES` | `1048576` (1 MiB) — одно сообщение браузера |
| `VNC_PROXMOX_MAX_MESSAGE_BYTES` | `67108864` (64 MiB) — одно сообщение PVE |

Оба лимита сообщений — положительные целые не более `268435456` (256 MiB);
пустая строка использует значение по умолчанию. CA должен существовать в контейнере и
содержать сертификаты; подключение файла или каталога добавляется в основной Compose.

## docker.env: инфраструктура и установщик

| Переменные | Назначение |
|------------|------------|
| `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB`, `PGDATA` | Инициализация PostgreSQL; в образце БД `labforge`, путь `/data/postgres` |
| `POSTGRES_HOST` | Адрес БД для приложения (`postgres` в Docker-сети) |
| `POSTGRES_MULTIPLE_DATABASES` | Дополнительные БД скрипта инициализации; образец `keycloak`; применяется на пустом PGDATA |
| `KC_DB`, `KC_DB_URL`, `KC_DB_USERNAME`, `KC_DB_PASSWORD` | SQL-хранилище Keycloak; в образце БД PostgreSQL `keycloak`, учётные данные основной PostgreSQL-роли |
| `KC_BOOTSTRAP_ADMIN_USERNAME`, `KC_BOOTSTRAP_ADMIN_PASSWORD` | Первоначальный доступ Keycloak; секрет, не ежедневный способ сброса пароля |
| `KEYCLOAK_REALM` | Область Keycloak установщика и auth-service |
| `KC_HOSTNAME` | Внешний HTTPS URL Keycloak |
| `FRONTEND_HOSTNAME`, `FRONTEND_DOMAIN` | Внешний URL и доменное имя Labforge для установщика/nginx |
| `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS` | Инициализация учётной записи брокера |
| `RABBITMQ_HOST`, `RABBITMQ_PORT`, `RABBITMQ_USER`, `RABBITMQ_PASS` | Соединение приложений с тем же брокером; пароли должны соответствовать |
| `GRAFANA_ADMIN_PASSWORD` | Первоначальный пароль локального admin Grafana |
| `REDIS_HOST`, `REDIS_PORT` | Адрес Redis для приложения |
| `AUTH_URL`, `CLUSTER_URL`, `DEPLOYMENT_URL`, `KROKI_URL`, `JOBSERVICE_URL` | Внутренние URL сервисов |

Параметры `KC_*` для установленного Keycloak можно добавить в `docker.env`,
например [хранилище доверия LDAP](../admin-guide/identity.md).
