# Справочник по API

Прикладные API общаются между собой и с веб-интерфейсом по HTTP внутри Docker-сети.
Браузер обращается к nginx по HTTPS; nginx завершает TLS и передаёт запросы
контейнерам по HTTP. Соединения сервисов с Keycloak через nginx и с PVE
используют HTTPS; см. [сетевые доступы](../install-guide/network-access.md#internal-connections).
Защищённые API используют
`Authorization: Bearer <token>`. Вход OAuth, возврат после входа и обмен учётными данными служебных клиентов
имеют собственную схему аутентификации и не требуют уже выданного Bearer-токена.
Требования ролей проверяются обработчиками, а не только наличием заголовка.

Ниже приведено описание HTTP-эндпоинтов каждого сервиса. Описание основано на определениях схем в библиотеке
`libraries/api-common` (каталоги `*/Schema.hs`) и проверках в обработчиках.
Это справочник текущих исходников: для установленного дистрибутива сверяйте его
версию, роли и параметры, не только URL. Обычным пользователям достаточно
[руководства студента](../user-guide/index.md) или [преподавателя](../usage-guide/index.md).

!!! warning "Некоторые GET изменяют ресурсы"

    GET развертывания, destroy, hide, power, snapshot/rollback и HTML copy/delete/cancel
    выполняют изменения. Не используйте их для health checks, предварительного
    просмотра ссылок, автоматического повторения или сканирования API.
    Принятие асинхронной операции не означает её завершения в PVE.

JSON-запросам нужен `Content-Type: application/json`. Используйте токен
с требуемыми ролями области Keycloak и правом на конкретный объект; секреты служебных клиентов
и токен PVE не заменяют пользовательский Bearer.
Пагинация/правила владения и политика снапшотов могут дополнительно ограничивать результат.

## Общие сущности

### PagedResponse

Многие эндпоинты возвращают постраничные списки. Тело ответа имеет вид:

```json
{
  "pageSize": 20,
  "total": 100,
  "objects": []
}
```

Страницы передаются параметром запроса `?page=<номер>`, начиная с 1.
`pageSize` задаёт сервис, это не универсальный входной параметр. Пример выше
показывает форму полей, а не реальную страницу из 100 пустых объектов.

### Ошибки

При ошибке сервисы возвращают JSON вида:

```json
{
  "type": "тип ошибки",
  "error": "человекочитаемое описание",
  "context": null
}
```

HTTP-статус и `type` проверяйте вместе; `context` может быть `null` или
объектом с дополнительными данными, например `message`. Не ожидайте поле
`message` вместо верхнего `error`. Ошибки обратного прокси, HTML и WebSocket
не обязаны иметь эту JSON-форму.

| Ситуация | Что проверить |
|----------|---------------|
| `401` / `403` | Срок токена, роли и владение объектом; повторный вход после изменения ролей |
| `400` / `404` | Поля JSON, реальные ID и состояние объекта; status не везде унифицирован |
| `409` snapshot/power | Недавний запрос; не отправлять действие многократно |
| `429` `taskConflict` | Задача с conflict key уже существует; проверить очередь/задачи |
| `5xx` | Работоспособность связанных сервисов |

## auth-service

Сервис авторизации — прокси к Keycloak. Реализует OAuth2-логин, валидацию токенов и управление
ролями/группами/пользователями. Схема — `AuthAPI` (`libraries/api-common/src/Auth/Schema.hs`).

| Метод | Путь | Описание |
|---|---|---|
| POST | `/api/auth` | Обмен токена (`GrantRequest` → `GrantResponse`). Используется для client-credentials авторизации сервисов |
| POST | `/api/auth/validate` | Валидация JWT-токена (`IntrospectResponse`). Требует роль `validate-users` |
| GET | `/api/auth/roles` | Список realm-ролей. Требует роль `role-read` |
| POST | `/api/auth/roles` | Создание роли (`RoleCreateRequest`). Требует роль `role-manage` |
| DELETE | `/api/auth/roles/{roleName}` | Удаление роли. Требует роль `role-manage` |
| GET | `/api/auth/capabilities` | Роли токена (роли области Keycloak) |
| GET | `/api/auth/login?redirectTo=` | Начало OAuth2-логина, редирект на Keycloak |
| GET | `/api/auth/logout` | Выход, очистка cookie и редирект на страницу выхода Keycloak |
| GET | `/api/auth/fail` | Страница ошибки логина |
| GET | `/api/auth/callback?code=&state=` | Callback OAuth2, выдаёт cookie `token` |
| GET | `/api/auth/groups?page=` | Список групп (страница). Требует роль `group-read` |
| GET | `/api/auth/groups/all` | Полный список групп. Требует роль `group-read` |
| GET | `/api/auth/group/{name}/members?page=` | Участники группы (страница). Требует роль `user-read` |
| GET | `/api/auth/group/{name}/members/all` | Все участники группы. Требует роль `user-read` |
| GET | `/api/auth/user/{id}/groups?page=` | Группы пользователя. Требует роль `user-read` |
| GET | `/api/auth/user/{id}/groups/all` | Все группы пользователя. Требует роль `user-read` |
| GET | `/api/auth/user/{id}` | Краткая информация о пользователе (`BriefUser`). Требует роль `user-read` |
| GET | `/api/auth/portal` | Редирект в консоль администрирования Keycloak |
| GET | `/api/auth/user/{id}/roles` | Realm-роли пользователя. Требует роль `role-read` |

## cluster-manager

Хранит данные о нодах Proxmox в базе данных и выбирает ноду для развертывания. Схема — `ClusterManagerAPI`
(`libraries/api-common/src/Cluster/Schema.hs`).

| Метод | Путь | Описание |
|---|---|---|
| GET | `/api/cluster/nodes?page=` | Список нод (страница, по 15). Требует роль `cluster-admin` |
| GET | `/api/cluster/nodes/{name}` | Информация о ноде по имени. Требует роль `cluster-admin` |
| POST | `/api/cluster/nodes` | Добавление ноды (`ClusterNode`). Требует роль `cluster-admin` |
| DELETE | `/api/cluster/nodes/{name}` | Удаление ноды. Требует роль `cluster-admin` |
| GET | `/api/cluster/deploy/node` | Выбор доступной ноды для развертывания (с учётом нагрузки и занятых VMID). Требует `cluster-admin` |
| GET | `/api/cluster/vm/{vmid}/node` | Поиск ноды, на которой запущена ВМ по VMID (`qemu/<vmid>`). Требует роль `websockify-service` |

### ClusterNode (JSON)

```json
{
  "name": "pve-1",
  "apiUrl": "https://pve.example:8006/api2/json",
  "ignoreSSL": false,
  "apiToken": "labforge@pve!service=replace-with-token-secret",
  "startVMID": 100
}
```

В `ClusterNode` URL включает `/api2/json`, токен задаётся без префикса
`PVEAPIToken=`; это отличается от Go gateway. Пример требует реальных
имени ноды, DNS/CA и отдельного PVE-токена. Ответы узлов содержат токен.

## deployment-api

Центральный сервис развертывания: хранит шаблоны, экземпляры стендов, управляет аллокацией VMID/дисплеев/сетей
и отправляет задачи в `jobservice`. Схема — `DeploymentAPI` (`libraries/api-common/src/Deployment/Schema.hs`).

### Работа с образами (шаблонами ВМ) { #vm }

| Метод | Путь | Описание |
|---|---|---|
| GET | `/api/deployment/templates?page=` | Список образов (`ConfigTemplate`). Требует `image-view` или `image-admin` |
| DELETE | `/api/deployment/templates/{id}` | Удаление образа. Требует `image-admin` |
| POST | `/api/deployment/templates` | Создание образа (`ConfigTemplate`). Требует `image-admin` |
| POST | `/api/deployment/templates/names/list` | Поиск образов по списку имён. Требует `image-view`/`image-admin` |

`ConfigTemplate` содержит `name` (уникальное имя), `id` (VMID шаблона PVE),
необязательные `envPath` (JSON значение по умолчанию `/usr/bin/env`) и `env` (объект строк
либо строки `KEY=value`; значение по умолчанию пустой). Веб-форма содержит имя и VMID.
Минимальный JSON: `{"name":"debian-template","id":10001}`.
Регистрация не клонирует ВМ; DELETE удаляет запись образа, а не PVE-шаблон.
Подробнее — [подготовка образа](../usage-guide/image-management.md).

### Работа с шаблонами развертывания

| Метод | Путь | Описание |
|---|---|---|
| GET | `/api/deployment/deployments?page=` | Список шаблонов развертывания. Требует `deployment-admin` или `deployment-create` |
| POST | `/api/deployment/deployments` | Создание шаблона (`DeploymentCreate`). Требует `deployment-admin`/`deployment-create` |
| GET | `/api/deployment/deployments/{id}` | Информация о шаблоне. Доступ владельцу/админу |
| DELETE | `/api/deployment/deployments/{id}` | Удаление шаблона. Только если нет никаких записей экземпляров этого шаблона |
| PATCH | `/api/deployment/deployments/{id}` | Обновление шаблона (`DeploymentCreate`) |
| GET | `/api/deployment/deployments/{id}/deploy/group?group=` | Развернуть стенды на группу |
| GET | `/api/deployment/deployments/{id}/destroy/group?group=&force=` | Уничтожить стенды группы (`force` — принудительно) |
| GET | `/api/deployment/deployments/{id}/snapshot/group?group=&snapname=&mask=&delete=&rollback=` | Групповой снапшот/откат/удаление снапшота |
| GET | `/api/deployment/deployments/{id}/power/group?group=&mask=&on=` | Вкл/выкл питания стендов группы |
| GET | `/api/deployment/deployments/{id}/hide?group=` | Скрыть/показать шаблон для группы |
| GET | `/api/deployment/deployments/{id}/instances?page=&group=` | Список экземпляров шаблона |
| GET | `/api/deployment/deployments/{id}/instances/stats?group=` | Статистика по состояниям экземпляров |
| GET | `/api/deployment/ownership/deployment/{userId}?page=` | Шаблоны, которыми владеет пользователь |

Групповые действия требуют владения шаблоном/административного доступа.
`group` — имя группы Keycloak; состав берётся на момент операции.
`force` — целое, принудительный режим при ненулевом значении.
`on`, `delete`, `rollback` — **QueryFlag**, а не JSON-поля; передавайте,
например, `?on` или `?delete`, а не рассчитывайте на трактовку `on=false`.
Маска — [список имён ВМ или исключений](../usage-guide/action-mask.md).
Не используйте `force` для обхода разбора незавершённых PVE-операций.

### Аллокация ресурсов

| Метод | Путь | Описание |
|---|---|---|
| GET | `/api/deployment/vmid/{node}/{instanceId}?amount=` | Выделить N VMID на ноде. Требует `deployment-alloc` |
| GET | `/api/deployment/display/{node}/{instanceId}?amount=` | Выделить N дисплеев на ноде. Требует `deployment-alloc`. **В текущей версии эндпоинт не функционален** |
| GET | `/api/deployment/network/{node}/{instanceId}?amount=` | Выделить N имён сетей (SDN). Требует `deployment-alloc` |
| GET | `/api/deployment/vm/allocations/amount/undeployed` | Карта нод → число неразвернутых VM. Требует `cluster-admin` |

### Экземпляры стендов

| Метод | Путь | Описание |
|---|---|---|
| GET | `/api/deployment/instances/my?page=` | Мои экземпляры |
| GET | `/api/deployment/instances/{id}` | Информация об экземпляре (`DeploymentInstance`) |
| GET | `/api/deployment/instances/{id}/power?on=` | Изменить питание стенда |
| GET | `/api/deployment/instances/{id}/destroy` | Уничтожить экземпляр |
| GET | `/api/deployment/instances/{id}/snapshot?snapname=&mask=&delete=&rollback=` | Снапшот/откат/удаление для экземпляра |
| PATCH | `/api/deployment/instances/{id}` | Частичное обновление (`DeploymentPatch`). Требует `deployment-instance-admin` |
| DELETE | `/api/deployment/instances/{id}` | Удалить **запись**, без destroy ВМ/сетей; владелец шаблона/админ |
| POST | `/api/deployment/instances/{id}/log` | Добавить строку в лог развертывания экземпляра |

### Операции над ВМ по порту { #vm_1 }

Порт — это ключ в виде VMID виртуальной машины. Эти эндпоинты используются фронтендом и websockify.

| Метод | Путь | Описание |
|---|---|---|
| GET | `/api/deployment/vm/{port}/power` | Текущее состояние питания |
| GET | `/api/deployment/vm/{port}/power/switch` | Переключить питание (с защитой от частых запросов) |
| GET | `/api/deployment/vm/{port}/networks` | Карта MAC-адрес → название сети |
| GET | `/api/deployment/vmport/access` | Проверка доступа к VNC-порту (заголовок `X-VM-PORT`). Используется nginx и websockify |
| GET | `/api/deployment/vm/{port}/snapshot/policy` | Политика снапшотов |
| GET | `/api/deployment/vm/{port}/snapshot?name=` | Создать снапшот |
| DELETE | `/api/deployment/vm/{port}/snapshot?name=` | Удалить снапшот |
| GET | `/api/deployment/vm/{port}/snapshot/list` | Список снапшотов |
| GET | `/api/deployment/vm/{port}/snapshot/rollback?name=` | Откат до снапшота |

### DeploymentCreate / DeploymentSnapshotPolicy (JSON)

```json
{
  "title": "lesson-api-demo",
  "vms": [{
    "clone_from": "debian-template",
    "name": "client",
    "clean_networks": true,
    "networks": [{"name": "vmbr10", "number": 0, "type": "virtio"}]
  }],
  "availableVMs": ["client"],
  "networks": [{"type": "existing", "name": "vmbr10"}],
  "snapshot": {"quota": 1, "deleteOwned": true, "useAny": false, "deleteAny": false}
}
```

Политика снапшотов: `quota` — лимит пользовательских снапшотов на ВМ, `deleteOwned` — удаление своих,
`useAny` — использование всех снапшотов (включая созданные администратором), `deleteAny` — удаление любых.

Полная [справка формата](deployment-format.md) описывает значения по умолчанию, сети и
cloud-init. Пример предполагает зарегистрированный образ и существующий
изолированный сетевой мост; он не создаёт DHCP. Нулевая квота снапшотов запрещает
пользовательское создание, а `useAny` отдельно определяет доступ к другим снапшотам.

## jobservice-api

Приём задач в очередь RabbitMQ и управление задачами. Схема — `JobserviceAPI`
(`libraries/api-common/src/Jobservice/Schema.hs`).

| Метод | Путь | Описание |
|---|---|---|
| POST | `/api/jobservice/message` | Отправка задачи (`JobserviceTask`). Требует роль `jobservice-send` |
| GET | `/api/jobservice/images/held` | Список образов, занятых развертываниями. Требует `image-view`/`image-admin` |
| GET | `/api/jobservice/image/{name}/usage` | Использование образа (по каким развертываниям). Требует `image-view`/`image-admin` |
| GET | `/api/jobservice/deployment/{id}/lock/{type}` | Проверка блокировки развертывания; см. ограничение типов ниже |
| DELETE | `/api/jobservice/task/{id}` | Удалить запись задачи / запросить остановку обработчика задач; автор, владелец шаблона или `jobservice-task-admin` |
| GET | `/api/jobservice/task/{id}/{status}` | Проверить статус и обновить время последнего сигнала активности; требует `jobservice-send`; отсутствующая запись возвращает `true` |
| POST | `/api/jobservice/task/{id}/{status}` | Установить статус задачи; требует `jobservice-send` |
| GET | `/api/jobservice/task/{id}` | Информация о задаче (`JobserviceTaskData`), с проверкой доступа |
| GET | `/api/jobservice/task?page=` | Список доступных задач (по 100); `jobservice-task-admin` видит все |
| DELETE | `/api/jobservice/task/group/{groupId}` | Удалить группу задач по action group ID, не группу Keycloak |

### JobserviceTask (JSON)

Это пример сообщения питания, которое серверная часть платформы отправляет
обработчику задач, а не рекомендуемый способ пользователя управлять чужими VM.
ID/UUID условные и должны соответствовать данным среды.

```json
{
  "key": "power-demo-instance",
  "meta": {
    "deployment": "demo-instance-id",
    "template": 5,
    "group": null,
    "user": "demo-user-uuid",
    "author": "demo-teacher-uuid"
  },
  "data": {"type": "powerInstance", "power": true, "mask": "client"}
}
```

Типы задач:

- `deployInstance` — развернуть стенд
- `destroyInstance` — уничтожить стенд
- `snapshotInstance` — создать снапшот (`snapshot`, `delete`, `mask`, `comment`)
- `rollbackInstance` — откат (`snapshot`, `mask`)
- `powerInstance` — питание (`power`, `mask`)
- `allocateNode` — выбор ноды
- `updateImages` — пересчёт использования образов

`key` и `meta` необязательны, `data.type` выбирает конкретный тип.
Если `meta` задан, `deployment` и `template` обязательны; `group`, `user`,
`author` должны быть представлены строками или `null`. Ответ при приёме:
`{"key":"созданный-id-задачи"}`. Задача с конфликтным ключом не будет
принята, пока существует другая с тем же ключом (HTTP `429`, `taskConflict`).

Отмена не откатывает ВМ/сети PVE. Статусы и метаданные исчезают после завершения,
отмены или служебной очистки; API не является долговременным журналом работ.
Подробнее — [задачи](../usage-guide/tasks.md).

## kroki-proxy

Прокси для отрисовки диаграмм Kroki (топологии стендов). Схема — `RenderAPI`
(`libraries/api-common/src/Kroki/Schema.hs`).

| Метод | Путь | Описание |
|---|---|---|
| GET | `/api/render/instance/{instanceKey}` | SVG-топология экземпляра стенда. Требует токен и доступ к данным стенда от автора запроса |

## frontend-server

Отдаёт HTML-страницы пользовательского интерфейса. Помимо статики (`/static/*`), реализует HTML-маршруты
(`PagesAPI` в `frontend-server/src/Api/Pages.hs`):

| Путь | Описание |
|---|---|
| `/` | Главная страница (список доступных стендов) |
| `/notfound`, `/internalerror`, `/norights` | Страницы ошибок |
| `/instance/{id}` | Страница стенда (топология, таблица подключений) |
| `/instance/{id}/schema` | Схема стенда |
| `/instance/{id}/delete` | Удаление стенда |
| `/vnc/{port}` и `/vnc/{port}/full` | Страница VNC-подключения |
| `/deployment/create` | Создание шаблона развертывания |
| `/deployment/my?page=` | Список шаблонов |
| `/deployment/{id}/edit` | Редактирование шаблона |
| `/deployment/{id}/copy` | GET создаёт копию описания шаблона, не дисков ВМ |
| `/deployment/{id}/delete` | GET удаляет шаблон при отсутствии экземпляров |
| `/instance/{id}/power?power=1` | GET включает питание стенда (`power=0` выключает) |
| `/deployment/{id}/instances` | Экземпляры шаблона |
| `/image/my?page=`, `/image/create`, `/image/{id}/delete` | Список / POST multipart регистрации / GET удаления записи образа |
| `/tasks?page=`, `/tasks/{id}/cancel`, `/tasks/group/{id}/cancel` | Просмотр и отмена задач |

## websockify-go

Проксирует VNC-трафик по WebSocket до консолей виртуальных машин. Не имеет публичного REST API: принимает
WebSocket-соединения на пути вида `/api/vm/{vmid}/vnc?token={vmid}`, которые nginx проверяет через
`/api/deployment/vmport/access`. Токен — это только VMID: имя ноды больше не зашивается в токен.

Порядок подключения:
1. По токену (VMID) запрашивается имя ноды у `cluster-manager` (`/api/cluster/vm/{vmid}/node`). Для этого сервис
   получает токен служебного клиента через `auth-service` (`KEYCLOAK_CLIENT_ID/SECRET`).
2. Найденная нода используется для открытия временного VNC прокси через Proxmox API (`vncproxy`), временный билет VNC и API
   учётные данные клиенту не передаются.
3. С проксируемым браузером выполняется отдельное согласование RFB без аутентификации, затем трафик ретранслируется.

Доступ периодически перепроверяется через `/api/deployment/vmport/access` (заголовок `Authorization` + `X-VM-PORT`);
при отзыве доступа соединение закрывается.

### Туннель Guacamole

`GET /api/guacamole` с WebSocket Upgrade открывает туннель, совместимый с
`Guacamole.WebSocketTunnel`. Адрес демона задаётся в `QUACD_URL`, например
`tcp://guacd:4822`. Без этой переменной маршрут отвечает `503`.

Единственный query-параметр — обязательный положительный `connectionId`.
Пример: `/api/guacamole?connectionId=43`. Прямые параметры адреса, протокола,
логина и пароля больше не принимаются; дополнительные query-параметры отклоняются
с `400`.

Пользовательский токен берётся из `Authorization: Bearer ...` либо cookie `token`
(заголовок имеет приоритет). При отсутствии токена шлюз отвечает `401`.
Перед открытием туннеля шлюз вызывает
`GET /api/deployment/connections/{connectionId}/credentials`, передавая собственный
сервисный Bearer-токен в `Authorization`, а сырой токен пользователя — в
`X-USER-TOKEN`. Для обоих маршрутов шлюза используется один кеш сервисного токена.
Из ответа используются `protocol`, `hostname`, `port`, `username`, `password`.
Параметры подключения и пользовательский токен в query не передаются.

Ошибки `401`, `403`, `404` от deployment-api возвращаются с тем же статусом;
некорректный ответ и остальные ошибки сервиса дают `502` (сетевой таймаут — `504`).
При `401` один раз обновляется сервисный токен и повторяется запрос.
Креды получаются заново при каждом открытии туннеля; фоновой проверки доступа нет.
В deployment-api сейчас проверяется активность пользовательского токена,
а проверка права на конкретное подключение ещё помечена `TODO`.
Экран при подключении — `1024×768`, DPI — `96`, форматы изображения — PNG и JPEG.

Для RDP временно включён `ignore-cert=true`: guacd не проверяет сертификат
RDP-сервера и допускает самоподписанные сертификаты. TLS-шифрование сохраняется,
но подлинность сервера по сертификату не проверяется.

В Guacamole JS: `client.connect(new URLSearchParams({ connectionId: "43" }).toString())`,
создав `Guacamole.WebSocketTunnel` с URL `/api/guacamole`.

## proxmox-fs-agent

Агент на гипервизоре, корректирует параметры ВМ, закрытые для API Proxmox (поле `args`, VNC-дисплей).
Реализует один эндпоинт:

| Метод | Путь | Описание |
|---|---|---|
| POST | `/args/vnc/{vmid}` | Установка VNC-дисплея для VM. Пример тела: `{"display": 15, "network": "127.0.0.1"}`. Требует Bearer-токен агента (`PROXMOX_AGENT_ACCESS_TOKEN`) |

**В текущей версии не используется и не поставляется в составе установщика системы.**
