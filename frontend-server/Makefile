run:
	stack run -- -v -p 8003

.PHONY: run build-image build-vnc

build-vnc:
	$(MAKE) -C ../single-vnc-page build

build-image: build-vnc deployment/Dockerfile
	docker build --network host -t frontend-server -f deployment/Dockerfile .
