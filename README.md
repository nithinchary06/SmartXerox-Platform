# SmartXerox Platform

Deployment and integration configuration for the SmartXerox microservices.

## Services

| Service | Port (internal) | Responsibility |
|---|---:|---|
| Shop | 8081 | Shop registration, status, QR |
| Document | 8082 | Upload, PDF validation, malware scan, private storage |
| Pricing | 8083 | Per-shop quote calculation |
| Order | 8084 | Order lifecycle and quote snapshot |
| Payment | 8085 | Mock payment, webhook, refund workflow |
| Printer | 8086 | Printer readiness and paper inventory |
| Print Queue | 8087 | Queue and local print agent coordination |
| Gateway | 8080 (host) | Single public API entry point |
| MySQL | 3306 (internal) | Service databases |
| ClamAV | 3310 (internal) | Document malware scanner |

## Prerequisites
- Docker Engine
- Docker Compose v2

## Start
1. Clone this repository.
2. Copy `.env.example` to `.env` and replace all secrets.
3. Run `bash bootstrap.sh` to clone the seven service repositories into `services/`.
4. Run `docker compose up --build -d`.
5. Check health: `http://localhost:8080/health`.

The service APIs are routed through the gateway:
- `/api/v1/shops`
- `/api/v1/documents`
- `/api/v1/pricing`
- `/api/v1/orders`
- `/api/v1/payments`
- `/api/v1/printers`
- `/api/v1/print-jobs`

## Important
- Payment provider is MOCK only. No real payments are processed.
- MySQL and ClamAV are internal to the Compose network.
- Document storage uses a persistent Docker volume and remains private.
- The local print agent is a separate deployment component and is not included yet.
- Change all development keys before exposing the gateway to the Internet.
- This Compose deployment has not yet been run end-to-end on a real Docker host; service CI tests are passing, but full deployment verification remains pending.

## Stop

    docker compose down

To delete local databases and uploaded files too (destructive):

    docker compose down -v
