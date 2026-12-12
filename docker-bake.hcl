variable "REGISTRY" {
  default = "docker.io/karimz1"
}

variable "IMAGE" {
  default = "imgcompress"
}

variable "TAG" {
  default = "local-dev"
}

variable "LOCAL_PLATFORM" {
  default = "linux/amd64"
}

group "default" {
  targets = ["app-local"]
}

target "runtime-base" {
  context    = "."
  dockerfile = "docker/debian13-base.yml"
  platforms  = ["linux/amd64", "linux/arm64"]
}

target "runtime-base-local" {
  inherits  = ["runtime-base"]
  platforms = [LOCAL_PLATFORM]
}

target "app" {
  context    = "."
  dockerfile = "Dockerfile"
  contexts = {
    runtime-base = "target:runtime-base"
  }
  platforms = ["linux/amd64", "linux/arm64"]
  tags      = ["${REGISTRY}/${IMAGE}:${TAG}"]
  attest    = [
    "type=sbom,generator=docker/buildkit-syft-scanner:latest",
    "type=provenance,mode=max",
  ]
}

target "app-local" {
  context    = "."
  dockerfile = "Dockerfile"
  contexts = {
    runtime-base = "target:runtime-base-local"
  }
  platforms = [LOCAL_PLATFORM]
  tags      = ["${REGISTRY}/${IMAGE}:${TAG}"]
  output    = ["type=docker"]
}
