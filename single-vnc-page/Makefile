YARN ?= yarn
STATIC_DIR ?= ../frontend-server/static

.PHONY: build

build:
	$(YARN) install --frozen-lockfile --non-interactive --production=false
	$(YARN) run check
	$(YARN) run build
	install -d "$(STATIC_DIR)/js" "$(STATIC_DIR)/css"
	install -m 644 dist/index.js "$(STATIC_DIR)/js/vnc.js"
	install -m 644 dist/index.css "$(STATIC_DIR)/css/vnc.css"
