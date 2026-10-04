# Мониторинг и журналы

Откройте `https://<домен Labforge>/grafana` или «Мониторинг» в верхнем меню.
Для просмотра достаточно `grafana-viewer`; `grafana-editor` и `grafana-admin`
дают больше прав. При ошибке входа проверьте назначение
[роли](../keycloak/users-role.md) и новую сессию, затем callback/CA Keycloak
по [руководству TLS](../install-guide/certificates.md#gateway-trust).

## Дашборды

В меню «Dashboards» выберите папку «Services».

![Папка Services с системными дашбордами Grafana](image/grafana1.png)

| Имя | Назначение | Ограничение |
|-----|------------|-------------|
| Docker Containers | CPU, память, диск, сеть контейнеров Labforge | Не показывает полный capacity/здоровье PVE |
| Container Logs | Docker logs через Alloy/Loki | Не является долговременным аудитом задач |

Скриншоты показывают пример интерфейса; доступность панелей зависит от
provisioning и запущенных сервисов. `running` контейнера не подтверждает
успешный вход, готовность гостевой ОС или работу VNC.

## Найдите причину инцидента

1. Запишите время с timezone, ID стенда/задачи, VMID и действие.
2. В «Container Logs» выберите **Container** и диапазон времени вокруг события.
3. Начните с нужного сервиса по таблице, затем сопоставьте события соседних.
4. Обновите панель и проверьте clock/timezone, если сообщения ещё не появились.

![Выбор контейнера и временного диапазона в Container Logs](image/grafana2.png)

| Симптом | Журналы сначала | Дополнительно |
|---------|-----------------|---------------|
| Ошибка входа/ролей | `labforge-auth`, `keycloak` | nginx, realm/client, срок токена |
| Шаблон/экземпляр не создаётся | `labforge-deployment`, `labforge-jobservice-api`, `labforge-jobservice` | Брокер, cluster-manager, PVE task |
| Нет подходящего PVE-узла | `labforge-cluster` | DNS/CA/API token, память/диск/VMID PVE |
| VNC постоянно отключается | `labforge-websockify`, `labforge-nginx` | Питание VM, права deployment, сеть до PVE |
| Не строится топология | `labforge-kroki-proxy`, `labforge-kroki` | Данные экземпляра, renderer |
| Панели пусты | `labforge-alloy`, `labforge-loki`, `labforge-prometheus` | Data sources, disk, временной диапазон |

Alloy обнаруживает контейнеры через Docker socket и передаёт записи Loki;
`refresh_interval=5s` относится к обновлению целей, а не обещанию доставки
каждой строки за пять секунд. Автообновление Grafana задаёт частоту запросов
панели отдельно. Prometheus в текущем Compose хранит метрики 7 дней;
журналы/панели не заменяют [backup](../admin-guide/backup-restore.md).

Если Grafana недоступна, оператор может собрать короткий фрагмент через
`lf_compose logs --since 15m --tail 100 <service>` с
[подготовленной командой Compose](../admin-guide/operations.md#compose-command).
Здесь `<service>` — имя Compose (`deployment-api`), а не container name.
Не включайте debug ради пересылки журналов: он может раскрыть окружение.
Перед отправкой удалите токены, cookie, пароли и персональные данные.
[Шаблон обращения](../admin-guide/support.md) перечисляет нужные сведения.
