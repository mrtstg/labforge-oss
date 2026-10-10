# Проверка обработки задач

Обычные тесты без внешних сервисов:

```bash
cd jobservice
stack test --fast jobservice:jobservice-test
```

Для интеграционных тестов выполните из корня репозитория:

```bash
docker compose -p labforge-jobservice-tests -f jobservice/test/docker-compose.yml up -d --wait
cd jobservice
JOBSERVICE_TEST_REDIS_PORT=16379 JOBSERVICE_TEST_AMQP_PORT=15673 stack test --fast jobservice:jobservice-test
cd ..
docker compose -p labforge-jobservice-tests -f jobservice/test/docker-compose.yml down
```

Контейнеры изолированы от рабочих сервисов и публикуют порты только на localhost.
Тесты используют отдельные очереди и ключи Redis, а HTTP API заменяются временным локальным сервером.
HTTP-клиент тестов не использует переменные окружения прокси.

Проверяются таймауты и отмена, освобождение лимита параллельности, продление и владение блокировками,
подтверждение доставок разных типов задач, ошибка записи результата, обработка прерванных попыток,
prefetch, закрытие канала и соединения.
Для воспроизведения сбоя RabbitMQ в тестовой конфигурации задан `consumer_timeout=5000`.
Проверка таймаута брокером выполняется примерно раз в минуту, поэтому эта часть тестов занимает около минуты.
Не переносите короткий таймаут и разрешение внешнего входа `guest` из тестовой конфигурации в рабочую систему.

Проверка сохранения ожидающих задач и гонок статусов выполняется в SQLite в памяти:

```bash
cd jobservice-api
stack test --fast jobservice-api:jobservice-api-test
```
