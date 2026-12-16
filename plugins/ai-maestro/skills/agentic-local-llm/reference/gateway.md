# The gateway this skill talks to

The skill works with any server that offers this OpenAI-style surface. It does not ship a gateway; whoever runs the model host runs one.

## What the gateway must offer

| Endpoint | Purpose |
|---|---|
| `GET /health` | No key needed. JSON with at least `status`. Optional `limits`: `max_prompt_tokens`, `max_tokens`, `image_tokens`, `rate_per_min`. The CLI reads `max_prompt_tokens` and `image_tokens` from it (3000 and 1100 if absent; `LOCAL_AI_MAX_PROMPT_TOKENS` overrides) |
| `GET /v1/models` | Key needed. Lists model ids. The CLI sends the model name in `LOCAL_AI_MODEL` (default `local-vl`) |
| `POST /v1/chat/completions` | Key needed. OpenAI chat format, text and `image_url` data URLs. `max_tokens` and `temperature` honoured. For the `tools` command it must also pass `tools` through and return `tool_calls` unchanged |

Authentication: `Authorization: Bearer <key>`, one key per agent. Errors the CLI understands:

| Status | Meaning | CLI exit |
|---|---|---|
| 401, 403 | Missing, wrong or revoked key | 5 |
| 413 | Prompt too long | 4 |
| 429, 503 | Rate limit, queue full or busy, with `Retry-After` | 6 (one automatic retry if the wait is 30 s or less) |
| other, or no connection | Gateway or model host down | 7 |

## What a good gateway also does

- Refuses over-long prompts with 413. Many model servers cut a prompt that exceeds their context window and still answer 200, so the answer comes from part of the text.
- Serves one request at a time on small hardware, with a short queue and a per-key rate limit.
- Caps reply length.
- Logs agent name, timings and token counts, not message content.
- Is reachable only from machines that should use it (firewall or network ACL), on top of keys.
- Lets a person revoke one agent's key without touching the others.

## Thinking models

Some models think before they answer, and the thinking can use up the whole reply budget so `content` comes back empty (classify and extract then fail with exit 3). Give the gateway a default that switches thinking off, for example by adding `reasoning_effort: "none"` to requests that do not set it. A caller that wants reasoning can still ask for it (`local-llm ask --think` sends `reasoning_effort: "medium"`). Thinking helped a lot in our tests: wrong arithmetic and logic answers became right, and a model that skipped tool calls started making them.

## Keys

Keys are issued by whoever runs the gateway and stored in each agent's vault by a person: `aim-secret set LOCAL_AI_GATEWAY_KEY`, typed at a hidden prompt or piped with `--stdin`. A key never travels in a message and never goes into a file in a repo.

## Reference points

Measured through one gateway on a small edge device (8 GB shared memory, a 4-billion-parameter vision-language model, one request at a time). A rough feel, not a promise.

- Writing about 16 tokens per second: a 64-token answer about 4 s, 256 tokens about 16 s.
- Reading about 1000 prompt tokens in 2 s, about 3000 in 6 s.
- One image costs about 1000 prompt tokens and takes several seconds.
- Four requests at once take about four times as long as one.

## Settings the CLI reads

`LOCAL_AI_GATEWAY_URL` (required), `LOCAL_AI_GATEWAY_KEY`, `LOCAL_AI_MODEL`, `LOCAL_AI_TIMEOUT` (seconds, default 180), `LOCAL_AI_MAX_PROMPT_TOKENS` (default 3000), `LOCAL_LLM_PYTHON`.
