NPM ?= npm
STATIC_DIR ?= ../frontend-server/static

.PHONY: build publish

build:
	$(NPM) ci --include=dev --no-fund
	$(NPM) run check
	$(NPM) run test
	$(NPM) run build

publish: build
	install -d "$(STATIC_DIR)/js" "$(STATIC_DIR)/css"
	install -m 644 dist/guacamole-console.js "$(STATIC_DIR)/js/guacamole-console.js"
	install -m 644 dist/guacamole-console.css "$(STATIC_DIR)/css/guacamole-console.css"
