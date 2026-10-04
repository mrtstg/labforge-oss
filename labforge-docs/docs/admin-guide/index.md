# Руководство администратора

Администратор платформы обслуживает Linux/Docker, Keycloak, базы и связь
с PVE. Администратор пользователей может работать только с Keycloak;
это не обязательно тот же человек. Не выдавайте полный доступ студентам
ради появления кнопок в меню.

## Новая установка

1. Прочитайте [требования](../install-guide/requirements.md).
2. Используйте [готовый GitHub bundle](../install-guide/installer.md).
3. Подготовьте [TLS и доверие CA](../install-guide/certificates.md).
4. Проверьте [сетевую матрицу](../install-guide/network-access.md).
5. Выполните [пост-установочные шаги](../install-guide/postinstall.md).

[Сборка исходников](../install-guide/repository.md) — отдельный вариант,
если требуется изменить код или собрать собственные образы.

## Доступ и эксплуатация

Для пользователей выберите realm из `KEYCLOAK_REALM`, а не `master`.
Используйте руководства [входа в Keycloak](../keycloak/entering-realm.md),
[создания пользователей](../keycloak/local-users.md),
[ролей](../keycloak/users-role.md) и [групп](../keycloak/creating-groups.md).

Перед работами зафиксируйте установленную версию, Compose-файлы и наличие
override. После изменения env контейнеры нужно пересоздать; простой restart
не перечитывает env-файлы. Сертификаты nginx требуют отдельной процедуры
[обновления](../install-guide/certificates.md#renewal).

При инциденте начните с [мониторинга](../usage-guide/monitoring.md),
[диагностики стендов](../usage-guide/deployment-errors.md) и
[известных ограничений](../known-issues.md). Пользовательский снапшот VM
не является резервной копией PostgreSQL, Keycloak или всей платформы.
