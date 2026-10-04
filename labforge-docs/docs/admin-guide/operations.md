# Ежедневная эксплуатация и обслуживание

Порядок рассчитан на текущий production Compose и один Linux-хост.
Проверяйте состояние перед занятием, после изменений и при инциденте.

## Подготовьте команду Compose { #compose-command }

Из каталога **действующей установки**, в Bash:

```bash
LABFORGE_COMPOSE=(docker compose --project-name labforge -f deployment/prod.docker-compose.yml)
# Если установка использует TLS override, добавьте его до профиля:
# LABFORGE_COMPOSE+=(-f deployment/tls.override.yml)
# Аналогично добавьте другие реально используемые override в прежнем порядке.
LABFORGE_COMPOSE+=(--profile app)
lf_compose() { "${LABFORGE_COMPOSE[@]}" "$@"; }
lf_compose config -q
lf_compose ps -a
```

Раскомментируйте строку override для готового bundle, установленного по
текущей инструкции. Повторите настройку в каждой новой shell-сессии.
Используйте этот же набор файлов во всех командах обслуживания: Make не
подключает override автоматически. Не печатайте полный `config`, он раскрывает env.

## Перед занятием

| Проверка | Ожидаемый результат | Если не так |
|----------|---------------------|-------------|
| `lf_compose ps -a` | Сервисы текущей версии работают, нет циклических рестартов | Посмотреть конкретный журнал и причину завершения |
| `docker exec labforge-db sh -ec 'pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB"'` | PostgreSQL принимает соединения | Проверить диск и журнал БД; не очищать `pgdata` |
| `docker exec redis redis-cli ping` | `PONG` | Проверить Redis и связанные блокировки/кеши |
| `docker exec labforge-rabbitmq rabbitmq-diagnostics -q ping` | Успешный ping брокера | Проверить брокер и учётные данные клиентов |
| `docker exec labforge-nginx nginx -t` | Конфигурация валидна | Проверить сертификаты/конфигурации/mounts |
| Вход тестовым участником и короткая VNC-сессия | Доступ соответствует роли, VM работает | Проверить пользовательскую цепочку, а не только `running` |
| Ресурсы хоста и PVE | Есть запас памяти, диска и свободные VMID | Ограничить массовый запуск и согласовать capacity |

```bash
df -h
docker system df
lf_compose logs --since 15m --tail 100 jobservice jobservice-api deployment-api
```

Проверяйте заполнение Docker storage, `pgdata`, мониторинговых каталогов и
хранилищ PVE отдельно. Лимиты VM/сетей в шаблоне не являются квотой CPU/RAM
кластера; `CONCURRENT_DEPLOYMENTS` ограничивает параллелизм, не резервирует ресурсы.
Не очищайте образы/volumes, нужные для rollback, ради освобождения места без
инвентаризации. Для журналов используйте [мониторинг](../usage-guide/monitoring.md).

## Окно обслуживания { #maintenance }

1. Согласуйте паузу занятия, сохранение результатов и время восстановления доступа.
2. Перед остановкой UI сохраните список текущих задач и экземпляров. Закройте
   новые запросы извне и остановите входящие UI/console компоненты:

    ```bash
    lf_compose stop nginx frontend websocket
    ```

3. Дождитесь завершения действующих задач. Сопоставьте сохранённый
   [список задач](../usage-guide/tasks.md) с журналами worker и принятыми
   PVE-операциями; UI уже остановлен. Очередь можно дополнительно проверить:

    ```bash
    docker exec labforge-rabbitmq rabbitmqctl list_queues name messages_ready messages_unacknowledged
    ```

4. При незавершённых операциях не считайте систему согласованной. Отмена не
   откатывает PVE; сверьте остатки до backup или upgrade.
5. После завершения остановите приложения-писатели и Keycloak/Grafana:

    ```bash
    lf_compose stop auth-service cluster-manager deployment-api kroki-proxy jobservice-api jobservice keycloak grafana
    ```

   PostgreSQL остаётся запущен для логических дампов. Повторно проверьте очередь;
   если остались сообщения, зафиксируйте состояние и выясните причину.
6. Для offline-копии мониторинговых файлов дополнительно остановите
   `prometheus`, `loki`, `alloy`. Работы с БД/файлами описаны в [backup/restore](backup-restore.md).

Если конфигурация не менялась, запустите уже созданные контейнеры через
`lf_compose start`. После изменения env/образов/Compose используйте
`lf_compose up -d` либо явное пересоздание нужных сервисов. В обоих случаях
повторите проверки и пользовательский пробный вход перед открытием доступа.
Полная процедура окна обслуживания сверена с исходниками, но на живой
платформе/PVE в рамках этой актуализации не выполнялась.
