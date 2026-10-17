# Документация Labforge

MkDocs-проект с руководствами студента, преподавателя, администратора
и технической справкой. Основной вход — [обзор](docs/index.md);
готовая установка публикует эти страницы по `/docs/`.

Для локальной работы нужны Python 3.13+ и Poetry. Из корня репозитория:

```bash
cd labforge-docs
poetry install --no-root
poetry run mkdocs serve
```

Проверка сборки:

```bash
LABFORGE_DOCS_SITE=$(mktemp -d /tmp/labforge-docs-site.XXXXXX)
poetry run mkdocs build --strict --site-dir "$LABFORGE_DOCS_SITE"
```

Навигация задаётся `mkdocs.yml`, содержимое — `docs/`, зависимости —
`pyproject.toml`/`poetry.lock`. Процесс обновления, источники истины и
границы проверки описаны в [сопровождении документации](docs/dev-guide/documentation.md).
Обычная установка платформы не требует локальной сборки этой документации:
начните с [готовый дистрибутив с GitHub](docs/install-guide/installer.md).
