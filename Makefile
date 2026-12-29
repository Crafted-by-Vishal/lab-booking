# Include variables from .envrc, if it exists
-include .envrc

.PHONY: db-up db-down db-reset psql vet staticcheck test check

COMPOSE := docker compose -f infra/docker-compose.yaml

db-up:
	$(COMPOSE) up -d --wait postgres

db-down:
	$(COMPOSE) down

db-reset:
	$(COMPOSE) down
	rm -rf infra/data

psql:
	$(COMPOSE) exec postgres psql -U booking -d booking

vet:
	go vet ./...

staticcheck:
	go run honnef.co/go/tools/cmd/staticcheck@latest ./...

test:
	go test -race ./...

check: vet staticcheck test
