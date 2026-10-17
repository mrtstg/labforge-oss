YARN ?= yarn
STATIC_DIR ?= ../frontend-server/static

.PHONY: build

build:
	$(YARN) install --frozen-lockfile --non-interactive --production=false
	$(YARN) run check
	$(YARN) run build
	node scripts/publish-assets.js "$(STATIC_DIR)"
