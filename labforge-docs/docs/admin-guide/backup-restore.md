# Резервное копирование и восстановление

Backup должен восстанавливать согласованную версию данных, настроек и образов.
Снапшот студенческой VM не сохраняет Keycloak или метаданные платформы.
Для полного восстановления отдельно нужны резервные копии/инвентаризация PVE.

!!! note "Статус проверки"

    Логические дампы PostgreSQL 15 и восстановление двух тестовых БД, ролей,
    владельцев, последовательностей и пароля проверены в двух временных
    контейнерах без сети. Восстановление настоящего realm Keycloak, всей
    платформы и VM PVE не выполнялось; перед использованием нужен отдельный
    rehearsal на изолированной инфраструктуре.

## Что сохранять

| Данные | Источник текущей установки | Значение при восстановлении |
|--------|---------------------------|-----------------------------|
| Labforge DB | `POSTGRES_DB`, по умолчанию `labforge` | Узлы и токены PVE, образы, шаблоны, экземпляры, задачи |
| Keycloak DB | Имя из `KC_DB_URL`, по умолчанию `keycloak` | Пользователи/UUID, группы, роли, клиенты, секреты, federation |
| Роли PostgreSQL | `pg_dumpall --globals-only` | Владельцы/права и парольные хеши; секретный файл |
| Конфигурация | `docker.env`, 8 env, `.clients.json`, `deployment`, все override | Домены, токены, настройки, mounts, CA и приватные ключи nginx |
| Образы и версия | Архив текущего bundle/экспорт собственных образов, image IDs, SHA | Совместимые бинарные файлы, схемы, документация |
| Grafana | `grafana` и provisioning в `deployment` | Пользовательские dashboards/настройки; копировать при остановленном сервисе |
| Метрики/журналы | `prometheus_data`, `loki-data` | История мониторинга; остановить писателей перед файловой копией |
| VM и сети PVE | Отдельная система backup PVE, VMID/узлы/сети/хранилища | Дампы БД не восстанавливают VM-диски или фактические сети |
| Redis/RabbitMQ | Текущее состояние контейнеров/очередей | Не считать надёжной резервной копией незавершённой работы |

RabbitMQ-сообщения публикуются как `NonPersistent`; текущий Compose не задаёт
именованные volumes Redis/RabbitMQ. Нельзя обещать восстановление очереди
после потери контейнеров. Не копируйте кеши/locks в новую среду вслепую и
не повторяйте задания только по восстановленным строкам БД.

## Согласованная копия

Выполните [окно обслуживания](operations.md#maintenance): запретите новые
операции, завершите или разберите текущие, остановите писателей приложения
и Keycloak. PostgreSQL должен остаться доступен. Эти два дампа создаются
последовательно, поэтому согласованность между БД обеспечивается паузой
писателей, а не общей SQL-транзакцией.

Из каталога установки, в Bash, создайте **новый** каталог вне checkout:

```bash
umask 077
LABFORGE_BACKUP_DIR=$(mktemp -d "$HOME/labforge-backup.XXXXXX")
(
    set -eu
    docker exec labforge-db sh -ec 'pg_dumpall --globals-only -U "$POSTGRES_USER"' > "$LABFORGE_BACKUP_DIR/globals.sql"
    docker exec labforge-db sh -ec 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$LABFORGE_BACKUP_DIR/labforge.dump"
    docker exec labforge-db sh -ec 'pg_dump -U "$POSTGRES_USER" -d keycloak -Fc' > "$LABFORGE_BACKUP_DIR/keycloak.dump"
    test -s "$LABFORGE_BACKUP_DIR/globals.sql"
    docker exec -i labforge-db pg_restore --list < "$LABFORGE_BACKUP_DIR/labforge.dump" > /dev/null
    docker exec -i labforge-db pg_restore --list < "$LABFORGE_BACKUP_DIR/keycloak.dump" > /dev/null
    tar -czf "$LABFORGE_BACKUP_DIR/private-config.tar.gz" \
        docker.env .clients.json auth.env cluster.env deployment.env frontend.env \
        kroki.env jobservice.env jobservice-api.env websockify.env deployment
    cd "$LABFORGE_BACKUP_DIR"
    sha256sum globals.sql labforge.dump keycloak.dump private-config.tar.gz > SHA256SUMS
    sha256sum -c SHA256SUMS
)
```

Если имя Keycloak DB изменено, замените `keycloak` в команде; имя файла архива
не меняет имя БД внутри дампа. Отдельно добавьте пользовательские override,
CA-файлы и конфигурации вне `deployment`. Сохраните версию bundle, фактические
image IDs, PostgreSQL major и список mounts в защищённом описании копии.

`pg_dump` сохраняет одну БД, globals сохраняет общие роли. `pg_restore --create`
создаёт БД с именем из дампа, а `-d postgres` задаёт только первоначальное
подключение. Подробнее: [pg_dumpall PostgreSQL 15](https://www.postgresql.org/docs/15/app-pg-dumpall.html)
и [pg_restore PostgreSQL 15](https://www.postgresql.org/docs/15/app-pgrestore.html).

Для файлов Grafana/мониторинга после остановки писателей создайте отдельный
архив с сохранением числовых UID/GID, используя административные права,
если каталоги недоступны вашему пользователю. Не архивируйте работающий
`pgdata` обычным `tar`; вместо этого используйте дампы выше либо отдельно
проверенную процедуру physical backup. Приватный ключ собственного CA
сохраняйте по процедуре вашей PKI отдельно от build context.

Права каталога не заменяют шифрование. Передайте копию в принятую организацией
защищённую систему backup, храните предыдущую проверенную копию и регулярно
восстанавливайте на отдельной среде. `pg_restore --list` и checksum проверяют
формат/целостность, но не заменяют пробное восстановление.

## Восстановление PostgreSQL на отдельном хосте { #restore-database }

Используйте доверенную копию и ту же major-версию PostgreSQL (здесь 15).
Нужен новый каталог установки; **не запускайте минимальный Compose до restore**:
его init-скрипт создаст БД/роли и вызовет конфликты. Проверьте SHA256SUMS.
Не используйте эти команды поверх действующего `pgdata`.

Сначала восстановите конфигурации/образы соответствующего релиза в новый
каталог, сохранив пути mounts и права. Рабочие PVE-адреса из backup до решения
о восстановлении должны быть недоступны из этой среды. Подготовьте новый
`pgdata` и отдельный bootstrap-пользователь, отсутствующий в `globals.sql`:

```bash
umask 077
LABFORGE_RECOVERY_DATA="$PWD/pgdata"
LABFORGE_RECOVERY_ENV=$(mktemp)
(
    set -eu
    test ! -e "$LABFORGE_RECOVERY_DATA"
    mkdir -m 700 "$LABFORGE_RECOVERY_DATA"
    printf 'POSTGRES_USER=labforge_restore
POSTGRES_DB=postgres
POSTGRES_PASSWORD=%s
' \
        "$(openssl rand -hex 24)" > "$LABFORGE_RECOVERY_ENV"
    docker run -d --name labforge-restore-db --network none \
        --env-file "$LABFORGE_RECOVERY_ENV" -e PGDATA=/data/postgres \
        --mount "type=bind,src=$LABFORGE_RECOVERY_DATA,dst=/data/postgres" \
        postgres:15-alpine
)
```

Если роль `labforge_restore` уже присутствует в копии, выберите другое имя
в env и последующих командах. Контейнер не публикует порты и не подключается
к PVE. Дождитесь готовности финального сервера через loopback:

```bash
docker exec labforge-restore-db pg_isready -h 127.0.0.1 -U labforge_restore -d postgres
```

Задайте `LABFORGE_BACKUP_DIR` каталогом проверенной копии и восстановите роли,
затем обе БД. Выполняйте блок только после успешной готовности:

```bash
(
    set -eu
    docker exec -i labforge-restore-db psql -v ON_ERROR_STOP=1 -U labforge_restore -d postgres < "$LABFORGE_BACKUP_DIR/globals.sql"
    docker exec -i labforge-restore-db pg_restore --exit-on-error --create -U labforge_restore -d postgres < "$LABFORGE_BACKUP_DIR/labforge.dump"
    docker exec -i labforge-restore-db pg_restore --exit-on-error --create -U labforge_restore -d postgres < "$LABFORGE_BACKUP_DIR/keycloak.dump"
)
```

При любой ошибке остановитесь: не игнорируйте конфликт ролей или существующие
БД. Проверьте наличие таблиц, записи/счётчики, владельцев, права и вход исходной
ролью с восстановленным паролем. Для повторного rehearsal подготовьте другую
чистую среду; не очищайте рабочие базы командами из этой инструкции.
После успешной проверки исходным superuser отключите LOGIN временной
bootstrap-роли; не удаляйте роль, владеющую объектами нового кластера.

Остановите и удалите **только** `labforge-restore-db`, сохранив bind-каталог
`pgdata`. Уберите временный env с bootstrap-паролем. Затем основной Compose
может использовать этот каталог с `PGDATA=/data/postgres` и восстановленными
исходными `POSTGRES_*`/`KC_DB_*`. Не переносите bootstrap-пароль в `docker.env`.

## Проверка всей платформы

До включения worker и открытия доступа:

1. Сверьте Labforge/Keycloak версии, UUID пользователей, группы/роли и секреты клиентов.
2. Сопоставьте восстановленные экземпляры с фактическими VMID/узлами/сетями PVE.
3. Решите судьбу незавершённых операций; старая БД и текущий PVE могут расходиться.
4. Проверьте DNS, SAN/срок сертификатов, CA внутри сервисов и gateway mounts.
5. После явного решения разрешите связь с нужным PVE и запуск приложений.
6. Проверьте вход, ограничения студента, шаблон, VNC, Grafana и одноразовое развертывание.

Восстановление данных не разрешает автоматически пересоздать или удалить
существующие VM. Запишите результаты и ограничения rehearsal до возвращения
платформы пользователям.
