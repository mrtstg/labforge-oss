# Руководство администратора

## Новая установка

1. Прочитайте [требования](../install-guide/requirements.md).
2. Используйте [готовый дистрибутив с GitHub](../install-guide/installer.md).
3. Подготовьте [TLS и доверие CA](../install-guide/certificates.md).
4. Проверьте [сетевую матрицу](../install-guide/network-access.md).
5. Выполните [пост-установочные шаги](../install-guide/postinstall.md).

[Сборка исходников](../install-guide/repository.md) — отдельный вариант,
если требуется изменить код или собрать собственные образы.

## Доступ и эксплуатация

Для пользователей выберите область Keycloak из `KEYCLOAK_REALM`, а не `master`.
Используйте руководства [входа в Keycloak](../keycloak/entering-realm.md),
[создания пользователей](../keycloak/local-users.md),
[ролей](../keycloak/users-role.md) и [групп](../keycloak/creating-groups.md).

Перед работами зафиксируйте установленную версию и изменения основного
`deployment/prod.docker-compose.yml`. После изменения окружения контейнеры нужно пересоздать; простой перезапуск
не перечитывает файлы окружения. Сертификаты nginx требуют отдельной процедуры
[обновления](../install-guide/certificates.md#renewal).

При инциденте начните с [мониторинга](../usage-guide/monitoring.md),
[диагностики стендов](../usage-guide/deployment-errors.md) и
[известных ограничений](../known-issues.md).
