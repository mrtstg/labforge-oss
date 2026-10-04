# Установка из готового дистрибутива { #bundle }

Загрузите `labforge.tar.gz` со
[страницы выпусков GitHub](https://github.com/mrtstg/labforge-oss/releases).
Архив содержит Docker-образы и конфигурации; компилировать сервисы
и VNC-консоль на сервере не требуется.

Инструкция рассчитана на новую установку на Linux x86-64 с двумя DNS-именами
и HTTPS 80/443. Сначала проверьте [требования](requirements.md), свободное
место и [сетевые доступы](network-access.md). Для существующей БД нужна
отдельная процедура обновления/восстановления.

## 1. Распаковка и загрузка образов

Скачайте архив выбранного выпуска на сервер и распакуйте в **новый** каталог:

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
| `KEYCLOAK_REALM` | Область Keycloak приложения, по умолчанию `ln2` |
| `KC_BOOTSTRAP_ADMIN_USERNAME`, `KC_BOOTSTRAP_ADMIN_PASSWORD` | Отдельная первоначальная учётная запись Keycloak `master`, новый пароль |
| `POSTGRES_USER`, `POSTGRES_PASSWORD` | Новые учётные данные PostgreSQL |
| `KC_DB_USERNAME`, `KC_DB_PASSWORD` | Те же значения, что `POSTGRES_USER`, `POSTGRES_PASSWORD` |
| `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS` | Пользователь и новый пароль брокера |
| `RABBITMQ_USER`, `RABBITMQ_PASS` | Те же значения, что соответствующие `RABBITMQ_DEFAULT_*` |
| `GRAFANA_ADMIN_PASSWORD` | Новый пароль локального Grafana `admin` |

Сохраните остальные внутренние адреса и имена БД из образца. Файл читается
Bash и Compose: для паролей подходит `openssl rand -hex 24`, не вставляйте
неэкранированные специальные символы оболочки или пробелы вокруг `=`. Уже созданные пароли
в PostgreSQL/RabbitMQ не меняются от редактирования окружения. При существующем
`pgdata` остановитесь. Защитите файлы окружения и `.clients.json` от публикации.

## 3. Домены и TLS

Подготовьте DNS для браузеров **и контейнеров**. Для внутреннего лабораторного
CA выпустите сертификаты с SAN через существующую Make-цель:

```bash
make build-ca
```

Команда кладёт нужные PEM-файлы в `deployment/nginx/ssl-prod`. При CA организации
поместите его сертификаты вместо выпуска своим CA. Проверьте SAN, цепочку,
ключи и настройте доверие по [инструкции TLS](certificates.md).
Затем обновите домены в nginx-конфигурации:

```bash
make replace-nginx
grep -n server_name deployment/nginx/conf.prod/labforge.conf deployment/nginx/conf.prod/keycloak.conf
```

nginx-образ дистрибутива содержит файлы сборщика. На шаге полного запуска они
будут заменены через `make copy-nginx-prod`. Эта операция меняет контейнер,
поэтому после его пересоздания копирование нужно повторить.
В `deployment/grafana/grafana.ini`, секции `[auth.generic_oauth]`, задайте
`tls_skip_verify_insecure = false`.

Для внутреннего CA подготовьте [доверие сервисов](certificates.md#private-trust)
после загрузки образов. Дополнительные публичные CA-файлы шлюза VNC/Grafana
подключаются в **основном** `deployment/prod.docker-compose.yml`.
Производная сборка требует Buildx; Node.js/Yarn и компиляция сервисов не нужны.

## 4. Минимальный стек и Keycloak

```bash
docker compose --project-name labforge -f deployment/prod.docker-compose.yml config -q
make deploy-prod-minimal
docker compose --project-name labforge -f deployment/prod.docker-compose.yml ps -a
```

Ожидаются пять сервисов: PostgreSQL, Keycloak, Redis, Loki и Alloy.
До создания клиентов выполните [проверки готовности](repository.md#minimal-start):
`pg_isready`, `SELECT 1` в БД `keycloak`, `redis-cli ping`, HTTP 200 внутри
Keycloak и вход первоначального администратора через `kcadm.sh`. Три контейнера
или строка «Running the server» не являются актуальным критерием готовности.
При ошибке смотрите журналы, повторите проверку после инициализации;
не продолжайте при повторных запусках или ошибках БД/авторизации.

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

## 5. SDN и шлюз VNC { #5-sdn-vnc-gateway }

В `jobservice.env` выберите `DEPLOY_SDN_ZONE`, по умолчанию `default`.
Создайте эту зону в PVE перед первым стендом.
В `websockify.env` заполните:

| Параметр | Значение |
|----------|----------|
| `PROXMOX_API_URL` | `https://pve.example.org:8006`, **без** `/api2/json` |
| `PROXMOX_API_TOKEN` | Полное значение `PVEAPIToken=user@pve!gateway=secret`; права консоли, включая `VM.Console` |
| `PROXMOX_CA_FILE` | Пусто при публичном CA; при внутреннем CA — путь в контейнере с [подключением CA-файла в основном Compose](certificates.md#gateway-trust) |
| `PROXMOX_INSECURE_SKIP_VERIFY` | `false` |

Для внутреннего CA до полного запуска подготовьте доверие образов и нужные
подключения файлов CA в основном Compose по [инструкции TLS](certificates.md#private-trust).
Сохраните остальные параметры и существующие подключения файлов и каталогов сервисов.

## 6. Полный запуск

Запустите стандартный Make-сценарий с основным Compose для эксплуатации:

```bash
docker compose --project-name labforge -f deployment/prod.docker-compose.yml --profile app config -q
make deploy-prod
make copy-nginx-prod
docker exec labforge-nginx nginx -t
docker restart labforge-nginx
docker compose --project-name labforge -f deployment/prod.docker-compose.yml --profile app ps -a
docker exec labforge-rabbitmq rabbitmq-diagnostics -q ping
```

Проверьте результат **каждого** `docker cp` до продолжения. После копирования
и перезапуска nginx использует ваши сертификаты и домены. При любом пересоздании
nginx из дистрибутива повторите копирование, проверку и перезапуск.

В текущем Compose ожидаются 20 сервисов. Проверьте повторные запуски, журналы БД,
авторизации, обработчика задач/API, HTTPS и `/docs/` на своём домене. При старом выпуске
состав и команды сверяйте с его файлами. `running` не заменяет проверку приложения.

## 7. Настройка и проверка

Выполните [пост-установочные шаги](postinstall.md): новый администратор
Labforge со сменой временного пароля, пользователи/группы/роли, SDN-зона,
PVE-узлы, образ ВМ и шаблон. Затем выполните
[проверки интерфейса, стенда, консоли, документации и Grafana](repository.md#verify-installation)
на одноразовом стенде. Первоначальный администратор Keycloak не заменяет
администратора Labforge; доступность API версии не доказывает все права PVE.

## Изменения после установки

После изменения окружения пересоздайте сервис через основной Compose с именем проекта `labforge` и профилем `app`; `make deploy-prod` применяет изменения.
`docker restart` не перечитывает окружение. Для сертификатов/конфигурации nginx
повторите `make copy-nginx-prod`, `nginx -t` и перезапуск по
[инструкции TLS](certificates.md#renewal).

Смотрите [решение проблем](repository.md#troubleshooting) и
[сетевую матрицу](network-access.md): интерфейс управления RabbitMQ на 15672 должен быть
доступен только администраторам. Текущий Compose с Keycloak `start-dev` и
широкими правами клиентов требует отдельной настройки защиты для публичной
эксплуатации. Обновление и восстановление существующих данных этой инструкцией
не покрываются.
