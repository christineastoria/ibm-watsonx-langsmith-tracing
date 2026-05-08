#!/bin/bash
# Sends a minimal OTLP trace to the collector to verify the pipeline works.
# Run after docker compose up. Check LangSmith for a trace named "watsonx-test".

TRACE_ID=$(python3 -c "import secrets; print(secrets.token_hex(16))")
SPAN_ID=$(python3 -c "import secrets; print(secrets.token_hex(8))")
NOW_NS=$(python3 -c "import time; print(int(time.time() * 1e9))")
END_NS=$(python3 -c "import time; print(int((time.time() + 0.5) * 1e9))")

echo "Sending test trace..."
echo "  Trace ID: ${TRACE_ID}"

curl -s -w "\n  HTTP %{http_code}\n" \
  -X POST http://localhost:4318/v1/traces \
  -H "Content-Type: application/json" \
  -d "{
    \"resourceSpans\": [{
      \"resource\": {
        \"attributes\": [{
          \"key\": \"service.name\",
          \"value\": { \"stringValue\": \"watsonx-orchestrate\" }
        }]
      },
      \"scopeSpans\": [{
        \"spans\": [{
          \"traceId\": \"${TRACE_ID}\",
          \"spanId\": \"${SPAN_ID}\",
          \"name\": \"watsonx-test\",
          \"kind\": 1,
          \"startTimeUnixNano\": \"${NOW_NS}\",
          \"endTimeUnixNano\": \"${END_NS}\",
          \"attributes\": [{
            \"key\": \"test\",
            \"value\": { \"stringValue\": \"hello-from-watsonx-collector\" }
          }]
        }]
      }]
    }]
  }"

echo ""
echo "Check LangSmith for the trace. It may take a few seconds to appear."
