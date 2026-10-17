# labforge-oss

Открытая платформа для автоматического развертывания стендов Proxmox в образовательном контуре

## Структура проекта

Проект представляет собой микросервисную платформу, которая включает в себя самостоятельно
разработанные компоненты, а также другие проекты с открытым исходным кодом (Keycloak, nginx, и.т.д)

## Документация

Основная информация расположена в каталоге `labforge-docs` в виде mkdocs-проекта, который можно запустить при помощи команд:

```bash
cd labforge-docs
poetry install --no-root # нужны Python 3.13+ и Poetry
poetry run mkdocs serve
```

Документация также включена в nginx-образ дистрибутива и доступна по адресу
`https://<домен Labforge>/docs/`. Для обычной установки рекомендуется
[готовый дистрибутив с GitHub](https://github.com/mrtstg/labforge-oss/releases): начните с
[требований](labforge-docs/docs/install-guide/requirements.md) и
[инструкции установщика](labforge-docs/docs/install-guide/installer.md).

Маршруты для [студента](labforge-docs/docs/user-guide/index.md),
[преподавателя](labforge-docs/docs/usage-guide/index.md) и
[администратора](labforge-docs/docs/admin-guide/index.md) разделены.
[Сопровождение документации](labforge-docs/docs/dev-guide/documentation.md)
описывает сборку и проверку соответствия релизу.

## Запуск проекта

Для запуска сервисов в среде разработки предлагается использовать оркестратор процессов [awo](https://github.com/mrtstg/awo). Конфигурация
включена в состав репозитория.

## Лицензирование

Компоненты проекта лицензируются под следующими лицензиями:

- MIT
- GPLv3
- BSD

Для точной информации изучите LICENSE-файл внутри директории проекта.
