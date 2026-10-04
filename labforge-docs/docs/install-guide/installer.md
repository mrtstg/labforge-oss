# Установка из готового bundle

!!! tip "Рекомендуемый способ установки"

    Используйте готовый `labforge.tar.gz` со
    [страницы релизов GitHub](https://github.com/mrtstg/labforge-oss/releases).
    Архив содержит Docker-образы и конфигурации; компилировать сервисы
    и VNC-консоль на сервере не требуется.

Инструкция рассчитана на новую установку на Linux x86-64 с двумя DNS-именами
и HTTPS 80/443. Сначала проверьте [требования](requirements.md), свободное
место и [сетевые доступы](network-access.md). Для существующей БД нужна
отдельная процедура обновления/восстановления.

## 1. Распаковка и загрузка образов

Скачайте архив выбранного релиза на сервер и распакуйте в **новый** каталог:

```bash
mkdir labforge
tar xzvf labforge.tar.gz -C labforge
cd labforge
make restore-images
```

Сохраните номер релиза. Прочитайте результат **каждого** `docker load`:
текущая Make-цель может скрыть ошибку ранней загрузки. Перед продолжением
убедитесь, что все образы из `IMAGES_LIST` в Makefile есть локально:

```bash
docker image ls
```

Не удаляйте архив или `images` до проверки успешной загрузки. Исходники
сервисов, Node.js и Yarn для загрузки готовых образов не нужны.

## 2. Общая конфигурация

```bash
umask 077
cp docker-sample.env docker.env
chmod 600 docker.env
```

Заполните `docker.env` до первого запуска БД:

| Параметры | Что задать |
|-----------|------------|
| `KC_HOSTNAME` | `https://auth.example.org`, без завершающего `/` |
| `FRONTEND_HOSTNAME`, `FRONTEND_DOMAIN` | `https://labforge.example.org` и `labforge.example.org` |
| `KEYCLOAK_REALM` | Realm приложения, по умолчанию `ln2` |
| `KC_BOOTSTRAP_ADMIN_USERNAME`, `KC_BOOTSTRAP_ADMIN_PASSWORD` | Отдельная bootstrap-учётная запись Keycloak `master`, новый пароль |
| `POSTGRES_USER`, `POSTGRES_PASSWORD` | Новые учётные данные PostgreSQL |
| `KC_DB_USERNAME`, `KC_DB_PASSWORD` | Те же значения, что `POSTGRES_USER`, `POSTGRES_PASSWORD` |
| `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS` | Пользователь и новый пароль брокера |
| `RABBITMQ_USER`, `RABBITMQ_PASS` | Те же значения, что соответствующие `RABBITMQ_DEFAULT_*` |
| `GRAFANA_ADMIN_PASSWORD` | Новый пароль локального Grafana `admin` |

Сохраните остальные внутренние адреса и имена БД из образца. Файл читается
Bash и Compose: для паролей подходит `openssl rand -hex 24`, не вставляйте
неэкранированные shell-символы или пробелы вокруг `=`. Уже созданные пароли
в PostgreSQL/RabbitMQ не меняются от редактирования env. При существующем
`pgdata` остановитесь. Защитите env-файлы и `.clients.json` от публикации.

## 3. Домены и TLS

Подготовьте DNS для браузеров **и контейнеров**. Получите сертификаты с SAN
и поместите четыре PEM-файла в `deployment/nginx/ssl-prod` по
[общей инструкции сертификатов](certificates.md#nginx-certificates).
Выполните проверки цепочки/ключей и обновите домены:

```bash
make replace-nginx
grep -n server_name deployment/nginx/conf.prod/labforge.conf deployment/nginx/conf.prod/keycloak.conf
```

Образ nginx из bundle содержит конфигурации и сертификаты сборщика.
Чтобы использовать ваши файлы **с первого запуска** и сохранить их при
пересоздании контейнера, создайте `deployment/tls.override.yml`:

```yaml
services:
  nginx:
    volumes:
      - ./nginx/ssl-prod:/etc/nginx/ssl:ro
      - ./nginx/conf.prod:/etc/nginx/conf.d:ro
```

Пути относительны каталогу первого Compose-файла (`deployment`).
Установите `tls_skip_verify_insecure = false` в секции `[auth.generic_oauth]`
файла `deployment/grafana/grafana.ini`.

Для внутреннего CA используйте **полный**
[пример override и настройку доверия](certificates.md#private-trust),
сохранив nginx mounts. Для производных сервисных образов потребуются Docker
Buildx и небольшая дополнительная сборка с публичными корнями CA; Node.js,
Yarn и компиляция самих сервисов не требуются.

## 4. Минимальный стек и Keycloak

```bash
docker compose --project-name labforge -f deployment/prod.docker-compose.yml config -q
make deploy-prod-minimal
docker compose --project-name labforge -f deployment/prod.docker-compose.yml ps -a
```

Ожидаются пять сервисов: PostgreSQL, Keycloak, Redis, Loki и Alloy.
До создания клиентов выполните [проверки готовности](repository.md#minimal-start):
`pg_isready`, `SELECT 1` в БД `keycloak`, `redis-cli ping`, HTTP 200 внутри
Keycloak и вход bootstrap-администратора через `kcadm.sh`. Три контейнера
или строка «Running the server» не являются актуальным критерием готовности.
При ошибке смотрите журналы, повторите проверку после инициализации;
не продолжайте при рестартах или ошибках БД/авторизации.

После готовности:

```bash
umask 077
make fill-keycloak
chmod 600 .clients.json
```

Выполните [проверку девяти клиентов и секретов](repository.md#service-environment)
через `jq -e`, затем:

```bash
make fill-envs
chmod 600 auth.env cluster.env deployment.env frontend.env kroki.env jobservice.env jobservice-api.env websockify.env
```

Проверьте все восемь файлов, отсутствие пустых/`null`/`<SECRET>` секретов,
`KEYCLOAK_URL` и `AUTH_CALLBACK_URL`. При корректном доверии установите
`KEYCLOAK_IGNORE_SSL=0` в `auth.env`. Повторный `fill-envs` сохраняет обычные
значения, но обновляет секреты клиентов и URL авторизации; проверяйте результат,
а не только код завершения Make.

## 5. SDN и VNC gateway

В `jobservice.env` выберите `DEPLOY_SDN_ZONE`, по умолчанию `default`.
Создайте эту зону в PVE перед первым стендом.
В `websockify.env` заполните:

| Параметр | Значение |
|----------|----------|
| `PROXMOX_API_URL` | `https://pve.example.org:8006`, **без** `/api2/json` |
| `PROXMOX_API_TOKEN` | Полное значение `PVEAPIToken=user@pve!gateway=secret`; права консоли, включая `VM.Console` |
| `PROXMOX_CA_FILE` | Пусто при публичном CA; при внутреннем CA — путь в контейнере с [read-only mount](certificates.md#gateway-trust) |
| `PROXMOX_INSECURE_SKIP_VERIFY` | `false` |

Для внутренних CA создайте производные образы и дополните уже подготовленный
`deployment/tls.override.yml` до полного запуска. Не перезаписывайте имеющиеся
параметры override сокращённым примером nginx.

## 6. Полный запуск

Используйте оба Compose-файла; **Make не подхватывает override**:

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
docker exec labforge-nginx nginx -t
docker exec labforge-rabbitmq rabbitmq-diagnostics -q ping
```

В текущем Compose ожидаются 20 сервисов. Проверьте рестарты, журналы БД,
авторизации, worker/API, доверие HTTPS и доступ к `/docs/` на вашем домене.
Если используется старый релиз, состав и команды сверяйте с его файлами.
`running` не заменяет проверку приложения. При read-only mounts не выполняйте
`make copy-nginx-prod` — файлы уже подключены с хоста.

## 7. Настройка и проверка

Выполните [пост-установочные шаги](postinstall.md): новый администратор
Labforge со сменой временного пароля, пользователи/группы/роли, SDN-зона,
PVE-узлы, VM-образ и шаблон. Затем выполните
[проверки UI, стенда, консоли, документации и Grafana](repository.md#verify-installation)
на одноразовом стенде. Bootstrap-администратор Keycloak не заменяет
администратора Labforge; доступность API версии не доказывает все права PVE.

## Изменения после установки

После изменения env используйте те же два `-f`, project name `labforge`
и профиль `app`, затем `up -d --force-recreate <service>`. `docker restart`
не перечитывает env. После замены mounted конфигураций/сертификатов nginx
выполните `docker exec labforge-nginx nginx -t` и `docker restart labforge-nginx`.
[Процедура без mounts](certificates.md#renewal) меняет только текущий контейнер.

Смотрите [решение проблем](repository.md#troubleshooting) и
[сетевую матрицу](network-access.md): management RabbitMQ на 15672 должен быть
доступен только администраторам. Текущий Compose с Keycloak `start-dev` и
широкими правами клиентов требует отдельной настройки защиты для публичной
эксплуатации. Обновление и восстановление существующих данных этой инструкцией
не покрываются.
