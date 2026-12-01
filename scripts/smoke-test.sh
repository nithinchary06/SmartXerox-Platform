#!/usr/bin/env bash
set -euo pipefail

BASE="http://localhost:8080"
SHOP_KEY="${SHOP_ADMIN_API_KEY:-change-this-shop-admin-key}"
DOC_KEY="${DOCUMENT_SERVICE_KEY:-change-this-document-service-key}"
ORDER_KEY="${ORDER_ADMIN_KEY:-change-this-order-admin-key}"
PAY_KEY="${PAYMENT_ADMIN_KEY:-change-this-payment-admin-key}"
PAY_SECRET="${PAYMENT_WEBHOOK_SECRET:-change-this-webhook-secret}"
PRINTER_KEY="${PRINTER_ADMIN_KEY:-change-this-printer-admin-key}"
QUEUE_KEY="${PRINT_QUEUE_ADMIN_KEY:-change-this-queue-admin-key}"
AGENT_KEY="${PRINT_AGENT_KEY:-change-this-print-agent-key}"

for i in $(seq 1 180); do
  if curl -fsS "$BASE/health" >/dev/null; then break; fi
  sleep 5
done
curl -fsS "$BASE/health" >/dev/null || { echo "Gateway health failed"; exit 1; }

# Wait for application health and scanner readiness before exercising APIs.
services=("shop-service:8081" "document-service:8082" "pricing-service:8083" "order-service:8084" "payment-service:8085" "printer-service:8086" "print-queue-service:8087")
for entry in "\${services[@]}"; do
  svc="\${entry%%:*}"
  port="\${entry##*:}"
  healthy=false
  for i in $(seq 1 120); do
    if docker compose exec -T "$svc" curl -fsS "http://localhost:$port/health" >/dev/null; then healthy=true; break; fi
    sleep 5
  done
  test "$healthy" = true || { echo "Health failed for $svc"; exit 1; }
done
scanner_ready=false
for i in $(seq 1 120); do
  if docker compose exec -T clamav clamdscan --ping=2 >/dev/null 2>&1; then scanner_ready=true; break; fi
  sleep 5
done
test "$scanner_ready" = true || { echo "ClamAV scanner failed to become ready"; exit 1; }

# Generate a valid one-page PDF with a small text stream.
python3 - <<'PY'
from pathlib import Path
nl = bytes([10])
stream = b"BT /F1 12 Tf 72 720 Td (SmartXerox E2E) Tj ET" + nl
objects = [
 b"<< /Type /Catalog /Pages 2 0 R >>",
 b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
 b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
 b"<< /Length " + str(len(stream)).encode() + b" >>" + nl + b"stream" + nl + stream + b"endstream",
 b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
]
data=b"%PDF-1.4" + nl
offsets=[0]
for i,obj in enumerate(objects,1):
 offsets.append(len(data))
 data+=f"{i} 0 obj".encode()+nl+obj+nl+b"endobj"+nl
xref=len(data)
data+=f"xref".encode()+nl+f"0 {len(objects)+1}".encode()+nl+b"0000000000 65535 f "+nl
for off in offsets[1:]: data+=f"{off:010d} 00000 n ".encode()+nl
data+=b"trailer"+nl+f"<< /Size {len(objects)+1} /Root 1 0 R >>".encode()+nl+b"startxref"+nl+str(xref).encode()+nl+b"%%EOF"+nl
Path("/tmp/smartxerox-e2e.pdf").write_bytes(data)
PY

# 1) Register shop and open it.
shop=$(curl -fsS -X POST "$BASE/api/v1/shops" -H "X-Shop-Admin-Key: $SHOP_KEY" -H "Content-Type: application/json" \
  -d '{"name":"E2E Xerox Shop","ownerName":"CI Owner","phone":"+919876543210","address":"Hyderabad, Telangana, India"}')
shop_id=$(echo "$shop" | jq -r '.id')
test -n "$shop_id" && test "$shop_id" != "null"
curl -fsS -X PATCH "$BASE/api/v1/shops/$shop_id/status" -H "X-Shop-Admin-Key: $SHOP_KEY" -H "Content-Type: application/json" -d '{"status":"OPEN"}' >/dev/null
curl -fsS "$BASE/api/v1/shops/$shop_id/availability" | jq -e '.acceptingOrders == true' >/dev/null
curl -fsS "$BASE/api/v1/shops/$shop_id/qr" -o /tmp/smartxerox-qr.png
test -s /tmp/smartxerox-qr.png

# 2) Upload a clean PDF.
document=$(curl -fsS -X POST "$BASE/api/v1/documents" -H "X-Document-Service-Key: $DOC_KEY" -F "file=@/tmp/smartxerox-e2e.pdf;type=application/pdf")
document_id=$(echo "$document" | jq -r '.id')
doc_hash=$(echo "$document" | jq -r '.sha256')
pages=$(echo "$document" | jq -r '.pageCount')
echo "$document" | jq -e '.scanStatus == "CLEAN" and .pageCount == 1' >/dev/null

# 3) Pricing quote.
curl -fsS -X POST "$BASE/api/v1/pricing/quote" -H "Content-Type: application/json" \
  -d "{\"shopId\":\"$shop_id\",\"pageCount\":$pages,\"copies\":1,\"selectedPageCount\":1,\"paperSize\":\"A4\",\"sides\":\"SIMPLEX\",\"color\":false}" \
  | jq -e '.total > 0' >/dev/null

# 4) Create order (server obtains its own quote).
order=$(curl -fsS -X POST "$BASE/api/v1/orders" -H "Content-Type: application/json" \
  -d "{\"shopId\":\"$shop_id\",\"documentId\":\"$document_id\",\"selectedPageCount\":1,\"copies\":1,\"paperSize\":\"A4\",\"sides\":\"SIMPLEX\",\"color\":false}")
order_id=$(echo "$order" | jq -r '.order.orderId')
order_token=$(echo "$order" | jq -r '.accessToken')
test -n "$order_id" && test -n "$order_token"

# 5) Create mock payment and send a signed success webhook.
payment=$(curl -fsS -X POST "$BASE/api/v1/payments" -H "Content-Type: application/json" \
  -d "{\"orderId\":\"$order_id\",\"orderAccessToken\":\"$order_token\",\"idempotencyKey\":\"e2e-payment-$order_id\"}")
payment_id=$(echo "$payment" | jq -r '.payment.paymentId')
gateway_payment_id=$(echo "$payment" | jq -r '.payment.gatewayPaymentId')
webhook="{\"eventId\":\"e2e-event-$order_id\",\"paymentId\":\"$gateway_payment_id\",\"eventType\":\"payment.succeeded\"}"
signature=$(python3 -c 'import hmac,hashlib,sys;print(hmac.new(sys.argv[1].encode(),sys.argv[2].encode(),hashlib.sha256).hexdigest())' "$PAY_SECRET" "$webhook")
curl -fsS -X POST "$BASE/api/v1/payments/webhooks/mock" -H "X-Gateway-Signature: $signature" -H "Content-Type: application/json" -d "$webhook" | jq -e '.processed == true' >/dev/null

# 6) Register printer, set online, and refill paper.
printer=$(curl -fsS -X POST "$BASE/api/v1/printers" -H "X-Printer-Admin-Key: $PRINTER_KEY" -H "Content-Type: application/json" \
  -d "{\"shopId\":\"$shop_id\",\"name\":\"E2E Printer\",\"model\":\"CI Model\",\"colorSupported\":false,\"duplexSupported\":true,\"supportedPaperSizes\":[\"A4\"]}")
printer_id=$(echo "$printer" | jq -r '.printerId')
curl -fsS -X PATCH "$BASE/api/v1/printers/$printer_id/status" -H "X-Printer-Admin-Key: $PRINTER_KEY" -H "Content-Type: application/json" -d '{"status":"ONLINE"}' >/dev/null
curl -fsS -X POST "$BASE/api/v1/printers/$printer_id/inventory/refill" -H "X-Printer-Admin-Key: $PRINTER_KEY" -H "Content-Type: application/json" \
  -d '{"paperSize":"A4","sheets":100,"lowStockThreshold":10,"idempotencyKey":"e2e-refill-100","actor":"CI","reason":"E2E refill"}' >/dev/null

# 7) Queue, dispatch, download, print, and complete.
job=$(curl -fsS -X POST "$BASE/api/v1/print-jobs" -H "Content-Type: application/json" \
  -d "{\"orderId\":\"$order_id\",\"orderAccessToken\":\"$order_token\",\"printerId\":\"$printer_id\",\"idempotencyKey\":\"e2e-job-$order_id\"}")
job_id=$(echo "$job" | jq -r '.jobId')
dispatch=$(curl -fsS "$BASE/api/v1/print-jobs/agent/next?printerId=$printer_id" -H "X-Print-Agent-Key: $AGENT_KEY")
echo "$dispatch" | jq -e ".jobId == \"$job_id\"" >/dev/null
curl -fsS "$BASE/api/v1/print-jobs/agent/$job_id/document" -H "X-Print-Agent-Key: $AGENT_KEY" -o /tmp/smartxerox-print.pdf
test -s /tmp/smartxerox-print.pdf
curl -fsS -X PATCH "$BASE/api/v1/print-jobs/agent/$job_id/status" -H "X-Print-Agent-Key: $AGENT_KEY" -H "Content-Type: application/json" -d '{"status":"PRINTING"}' | jq -e '.status == "PRINTING"' >/dev/null
curl -fsS -X PATCH "$BASE/api/v1/print-jobs/agent/$job_id/status" -H "X-Print-Agent-Key: $AGENT_KEY" -H "Content-Type: application/json" -d '{"status":"COMPLETED"}' | jq -e '.status == "COMPLETED"' >/dev/null
curl -fsS "$BASE/api/v1/orders/$order_id" -H "X-Order-Access-Token: $order_token" | jq -e '.status == "READY_FOR_PICKUP"' >/dev/null
curl -fsS "$BASE/api/v1/payments/$payment_id" -H "X-Order-Access-Token: $order_token" | jq -e '.status == "VERIFIED"' >/dev/null

echo "SmartXerox E2E smoke test PASSED: shop -> document -> pricing -> order -> payment -> printer -> queue -> print -> pickup."
