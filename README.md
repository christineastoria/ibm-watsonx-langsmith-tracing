# WatsonX Orchestrate → LangSmith via OpenTelemetry

Send traces from WatsonX Orchestrate agents to LangSmith using a standard OpenTelemetry Collector.

## Why this works

WatsonX Orchestrate emits standard [OpenTelemetry (OTLP)](https://opentelemetry.io/docs/specs/otlp/) traces. Today the only built-in observability destination is Langfuse, but because the underlying protocol is OTLP, you can route those same traces to any OTLP-compatible backend — including [LangSmith](https://docs.langchain.com/langsmith/observability).

This repo provides an OTel Collector config that:

1. **Receives** OTLP traces from WatsonX Orchestrate (on port 4318)
2. **Transforms** WatsonX span attributes into [LangSmith's supported conventions](https://docs.langchain.com/langsmith/trace-with-opentelemetry) (OpenInference semantic conventions, `gen_ai.*` attributes)
3. **Exports** to [LangSmith's OTel ingestion endpoint](https://docs.langchain.com/langsmith/trace-with-opentelemetry)

No code changes, no SDK wrapping — just an infrastructure-level routing layer.

This works for any agent running on WatsonX Orchestrate, regardless of how it was built:

- **No-code agents** built in the WatsonX Orchestrate UI (workflow builder, skill-based agents)
- **ADK agents** built with the Agent Development Kit and deployed to Orchestrate

The trace export is configured at the platform level, so every agent execution gets traced automatically once it's enabled.

```
WatsonX Orchestrate
    ↓  OTLP/HTTP
OTel Collector (this repo)
    ↓  OTLP/HTTP
LangSmith
```

## What gets traced

| WatsonX span | Shows up in LangSmith as | Data captured |
|---|---|---|
| `LangGraph` (root) | Chain | Full agent input/output |
| `agent` | Chain | Agent node with LangGraph metadata |
| `WatsonxChatModel.chat` | LLM | Model name, input messages, output, token usage |
| `tools` | Chain | Tool orchestration node |
| MCP tool calls | Chain | Tool input/output |
| `answer` | Chain | Final response |

## Prerequisites

- Docker
- A LangSmith API key → [smith.langchain.com](https://smith.langchain.com)
- A WatsonX Orchestrate account with API access (Settings → API details)
- WatsonX Orchestrate ADK CLI (Python 3.11–3.13):
  ```bash
  python3 -m venv .venv && source .venv/bin/activate
  pip install -r requirements.txt
  ```
- ngrok (for testing) → `brew install ngrok`

## Quick start

### 1. Create a `.env` file

Copy the example and fill in your keys:

```bash
cp .env.example .env
```

At minimum you need:

```bash
LANGSMITH_API_KEY=lsv2_pt_xxxxx
```

### 2. Start the collector

```bash
docker compose up -d
```

### 3. Verify it's running

```bash
curl -s -o /dev/null -w "%{http_code}\n" http://localhost:4318/v1/traces
# → 405 (expected — it only accepts POST)
```

### 4. Expose the collector (SaaS only)

WatsonX Orchestrate SaaS needs a public URL to send traces to. For local testing, use ngrok:

```bash
ngrok http 4318
```

Note the forwarding URL (e.g. `https://abc123.ngrok-free.app`).

### 5. Configure WatsonX Orchestrate

Use the ADK CLI to set up the observability integration. WatsonX Orchestrate uses the Langfuse integration path for this — you're just pointing the trace destination URL at your collector instead of at Langfuse.

```bash
# Set up your environment
orchestrate env add --name saas --url "<your WO_INSTANCE URL>"
orchestrate env activate saas

# Configure the trace destination
orchestrate settings observability langfuse configure \
  --url "https://<your-ngrok-url>/v1/traces" \
  --api-key "not-used-placeholder" \
  --health-uri "https://cloud.langfuse.com" \
  --config-json '{"public_key":"not-used-placeholder"}'
```

A few notes on the flags:
- `--url` is where traces actually go — your collector.
- `--api-key` and `public_key` are required by the CLI but not used by the collector. Any string ≥10 characters works.
- `--health-uri` is only used for a connectivity check. Pointing it at `cloud.langfuse.com` satisfies the check. In production you'll point this at your collector's own health endpoint (see below).

### 6. Run an agent

Chat with an agent in the WatsonX Orchestrate UI. Traces appear in LangSmith within seconds.

Watch the collector logs:

```bash
docker compose logs otel-collector -f
```

## Developer Edition (local)

If you're running the Developer Edition locally instead of SaaS, you don't need ngrok. WatsonX Orchestrate runs in Docker, so use `host.docker.internal` to reach the collector on your host machine:

```bash
orchestrate env activate local
orchestrate settings observability langfuse configure \
  --url "http://host.docker.internal:4318/v1/traces" \
  --api-key "not-used-placeholder" \
  --health-uri "http://host.docker.internal:3000" \
  --config-json '{"public_key":"not-used-placeholder"}'
orchestrate server start -e .env --with-langfuse --accept-terms-and-conditions
```

The `docker-compose.yml` includes a lightweight health endpoint on port 3000 for this case.

## Production deployment

In production, replace ngrok with a real hostname for the collector and add a proper health endpoint.

### Deploy the collector

The collector is a single stateless container — deploy it however you run containers (Kubernetes, ECS, a VM with Docker, etc.). Use the same `otel/opentelemetry-collector-contrib` image and mount your config file. Store `LANGSMITH_API_KEY` as a secret (K8s Secret, AWS Secrets Manager, etc.).

### Add a real health endpoint

Add the collector's built-in health check extension to your config:

```yaml
extensions:
  health_check:
    endpoint: "0.0.0.0:13133"

service:
  extensions: [health_check]
  pipelines:
    traces:
      receivers: [otlp]
      processors: [transform]
      exporters: [otlphttp/langsmith]
```

This serves a `200 OK` on port 13133 that you can use for the `--health-uri` flag and as a readiness probe.

### Production config changes

**Remove the debug exporter** to reduce log noise:

```yaml
exporters: [otlphttp/langsmith]   # remove 'debug' from the list
```

**Add retry and queue settings** for reliability:

```yaml
exporters:
  otlphttp/langsmith:
    traces_endpoint: "https://api.smith.langchain.com/otel/v1/traces"
    compression: none
    headers:
      x-api-key: "${LANGSMITH_API_KEY}"
    retry_on_failure:
      enabled: true
      max_elapsed_time: 300s
    sending_queue:
      enabled: true
      num_consumers: 4
      queue_size: 1000
```

### TLS

WatsonX Orchestrate SaaS sends traces over the public internet, so the collector needs HTTPS. Put it behind a reverse proxy (Nginx, Caddy, cloud ALB) that terminates TLS, or configure TLS directly on the OTLP receiver.

### Point WatsonX Orchestrate at it

```bash
orchestrate settings observability langfuse configure \
  --url "https://otel-collector.yourcompany.com/v1/traces" \
  --api-key "not-used-placeholder" \
  --health-uri "https://otel-collector.yourcompany.com:13133" \
  --config-json '{"public_key":"not-used-placeholder"}'
```

### Verify

```bash
# Health check
curl https://otel-collector.yourcompany.com:13133
# → 200

# Test trace
bash test-trace.sh
# → check LangSmith
```

The collector is stateless and horizontally scalable — put a load balancer in front if you need more throughput.

## Attribute mapping reference

The collector transforms WatsonX span attributes so [LangSmith renders them correctly](https://docs.langchain.com/langsmith/trace-with-opentelemetry). See LangSmith's full list of supported OpenTelemetry attributes and events in their docs.

| WatsonX attribute | Mapped to | Purpose |
|---|---|---|
| `input` | `input.value` | Span inputs (OpenInference) |
| `output` | `output.value` | Span outputs (OpenInference) |
| `llm.model_name` | `gen_ai.request.model` | Model name display |
| — | `gen_ai.system` = `watsonx` | Provider label |
| `langfuse.user.id` | `langsmith.metadata.user_id` | User ID metadata |
| `workflow.name` | `langsmith.metadata.agent_name` | Agent name metadata |
| Has `llm.model_name` | `openinference.span.kind` = `LLM` | Renders as LLM run type |
| Has `langchain.chain.name` | `openinference.span.kind` = `CHAIN` | Renders as Chain run type |
| All other spans | `openinference.span.kind` = `CHAIN` | Default run type |

See `otel-collector-config.yaml` for the full transform rules. For more on how LangSmith maps these attributes to its trace UI, see the [LangSmith OTel attribute mapping docs](https://docs.langchain.com/langsmith/trace-with-opentelemetry).
