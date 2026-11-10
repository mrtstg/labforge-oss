run:
	stack run -- -v -p 8003

.PHONY: run build-image build-vnc

build-vnc:
	$(MAKE) -C ../single-vnc-page build

build-guac:
	$(MAKE) -C ../guacamole-console publish

build-image: build-vnc build-guac deployment/Dockerfile
	docker build --network host -t frontend-server -f deployment/Dockerfile .
