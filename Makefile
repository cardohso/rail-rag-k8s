.DEFAULT_GOAL := help
SHELL := /usr/bin/env bash

help: ## List targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-14s %s\n", $$1, $$2}'

all: ## One-command setup: cluster, image, monitoring, autoscaling, app, smoke test
	$(MAKE) up
	$(MAKE) image
	$(MAKE) monitoring
	$(MAKE) autoscaling
	$(MAKE) deploy
	$(MAKE) smoke-test

up: ## Create the kind cluster
	scripts/up.sh

down: ## Delete the cluster
	scripts/down.sh

status: ## Nodes and pods
	kubectl --context kind-rail-k8s get nodes,pods -A

image: ## Build the api image (runs its tests) and load it into kind
	scripts/build-image.sh

monitoring: ## Install Prometheus, Alertmanager and Grafana
	scripts/install-monitoring.sh

autoscaling: ## Install metrics-server and KEDA
	scripts/install-autoscaling.sh

deploy: ## Install or upgrade the release with the dev values; waits until the api is ready
	helm upgrade --install rail-rag charts/rail-rag --kube-context kind-rail-k8s -n rail --create-namespace -f charts/rail-rag/values-dev.yaml
	kubectl --context kind-rail-k8s -n rail rollout status deploy/rail-rag-api --timeout=20m

baseline: ## Measure the memory of the empty cluster
	scripts/measure-baseline.sh

machine: ## Print machine and tool versions as JSON
	scripts/machine-info.sh

lint: ## shellcheck, chart validation, chart-testing, secret scan
	shellcheck -x scripts/*.sh tests/*.sh
	scripts/chart-validate.sh
	ct lint --all --config ct.yaml
	gitleaks detect --source . --no-banner --redact

chart-validate: ## helm lint + kubeconform for every values overlay (no yamllint needed)
	scripts/chart-validate.sh

netpol-test: ## Prove the NetworkPolicies are enforced (needs a running release)
	tests/netpol-test.sh

alert-test: ## Take Qdrant down and check the 503, the Ready pods and the alert (about 5 min)
	tests/alert-qdrant-test.sh

alert-rules-test: ## Make five alerts fire by staging their faults (needs make all; about 30 min)
	tests/alert-rules-test.sh

smoke-test: ## Probes, one question and the metrics (needs a release with the fake generator)
	tests/smoke-test.sh

quality-gate: ## goldpass with the real generator (needs your own Secret; uses your quota)
	scripts/quality-gate.sh

secrets: ## Secret scan of the working tree and git history
	gitleaks detect --source . --no-banner --redact

.PHONY: help all autoscaling up down status image monitoring deploy alert-test alert-rules-test baseline machine lint chart-validate netpol-test smoke-test quality-gate secrets
