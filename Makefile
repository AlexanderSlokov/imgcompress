REGISTRY ?= docker.io/karimz1
IMAGE ?= imgcompress
TAG ?= local-dev
IMAGE_REF ?= $(REGISTRY)/$(IMAGE):$(TAG)
LOCAL_PLATFORM ?= linux/amd64
BUILDX_BUILDER ?= imgcompress-builder

.PHONY: build build-local scan trivy lint unit integration e2e feature-flags local simci ensure-builder

ensure-builder:
	@./scripts/ensureBuildxBuilder.sh $(BUILDX_BUILDER)

# Multi-arch build used for release validation. The CI deployment workflow is
# responsible for pushing published images.
build: lint ensure-builder
	REGISTRY="$(REGISTRY)" IMAGE="$(IMAGE)" TAG="$(TAG)" \
	docker buildx bake \
		--builder $(BUILDX_BUILDER) \
		-f docker-bake.hcl \
		app

# Single-platform build loaded into the local Docker daemon, used by scan/local testing.
build-local: lint ensure-builder
	REGISTRY="$(REGISTRY)" IMAGE="$(IMAGE)" TAG="$(TAG)" LOCAL_PLATFORM="$(LOCAL_PLATFORM)" \
	docker buildx bake \
		--builder $(BUILDX_BUILDER) \
		-f docker-bake.hcl \
		app-local

scan: build-local
	IMAGE_REF="$(IMAGE_REF)" ./scripts/runTrivyImageScan.sh

deploy-local: lint
	PORT_HOST=8080 NO_CACHE=true ./scripts/runLocalDockerBuildTester.sh

deploy-local-dev-mode: lint 
	PORT_HOST=8080 \
	NO_CACHE=false \
	DEV_MODE=true \
	./scripts/runLocalDockerBuildTester.sh

trivy: scan

lint:
	./scripts/runPythonLint.sh

unit: lint
	./scripts/runUnitTests.sh

integration: lint
	./scripts/runIntegrationTests.sh

e2e: lint
	./scripts/run-e2e.sh

feature-flags: lint
	./scripts/runFeatureFlagsDockerE2E.sh

local: lint
	./scripts/runLocalDockerBuildTester.sh

# Simulate the full GitHub Actions CI locally: builds the devcontainer,
# runs lint + tests inside it, builds the app image, runs E2E.
simci: lint
	./scripts/simulateCiTests.sh
