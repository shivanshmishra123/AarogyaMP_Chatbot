# GPU Server Setup (NVIDIA) — AarogyaMP

The Docker stack runs Ollama on CPU by default. To use an NVIDIA GPU, apply the
GPU override. This is the only server-side change needed; no app code changes.

## 1. Host prerequisites

```bash
# NVIDIA driver is installed and the GPU is visible:
nvidia-smi

# NVIDIA Container Toolkit (Ubuntu/Debian example):
sudo apt-get install -y nvidia-container-toolkit
sudo nvidia-ctk runtime configure --runtime=docker
sudo systemctl restart docker

# Verify Docker can see the GPU:
docker run --rm --gpus all nvidia/cuda:12.4.0-base-ubuntu22.04 nvidia-smi
```

If the last command does not show the GPU, fix the driver/toolkit before continuing.
Otherwise Ollama will silently run on CPU.

## 2. Start the stack with the GPU

```bash
cd server
./start.sh --gpu
```

`./start.sh` auto-detects the NVIDIA runtime and adds `docker-compose.gpu.yml`.
`--gpu` forces it and fails if the GPU is not available to Docker. `--cpu` forces CPU.

`docker-compose.gpu.yml` adds:

```yaml
services:
  ollama:
    gpus: all
```

This needs Docker Compose v2.30+. On older Compose, use a `deploy.resources`
reservation with `driver: nvidia`, `count: all`, `capabilities: [gpu]`.

## 3. Pick a model

Same launcher, one flag:

```bash
# Best small English/Hindi/Hinglish balance (tested quality):
./start.sh --gpu --model gemma3:4b

# Strong multilingual option on a bigger GPU:
./start.sh --gpu --model qwen2.5:7b

# English-focused:
./start.sh --gpu --model llama3.1:8b
```

The API container follows `OLLAMA_MODEL` automatically. Keep
`LLM_MAX_TOKENS=800` for a wider differential; set `400` for speed.

Set parallelism to what the GPU can hold:

```env
OLLAMA_NUM_PARALLEL=2
OLLAMA_MAX_QUEUE=20
```

Do not set 4 just because the CPU has cores; each parallel slot needs KV-cache
memory on the GPU.

## 4. Verify the GPU is actually used

```bash
# During a request, this should show ollama using GPU memory:
watch -n 1 nvidia-smi

# Or inspect the API logs:
docker compose logs -f ollama
```

## 5. Benchmark before committing to a model

```bash
cd ..
PYTHONPATH=server ./server/.venv/bin/python -m server.scripts.benchmark_ollama \
  --model gemma3:4b --runs 5
```

It runs the real assessment prompt and prints min/p50/p95/max seconds.

## Sub-5-second expectations

These are rough; measure on the actual GPU. “One request” means ~600 prompt tokens
plus ~400–800 output tokens.

| GPU class | 1B–2B | gemma3:4b | qwen2.5:7b / llama3.1:8b |
|---|---|---|---|
| T4 16 GB | ~3–6 s | ~8–15 s | ~15–30 s |
| L4 24 GB / A10 24 GB | ~2–4 s | ~4–8 s | ~8–16 s |
| A100 40/80 GB | <2 s | ~2–4 s | ~4–7 s |
| H100 | <1–2 s | ~1–3 s | ~3–5 s |
| CPU-only, 120 GB RAM | ~8–20 s | ~20–40 s | ~40–90 s |

**To reliably hit under 5 seconds:** use an L4/A10 or better with `gemma3:4b` and
`LLM_MAX_TOKENS=400`, or a 1B–2B model on a T4. A T4 with `gemma3:4b` at 800 output
tokens will not guarantee sub-5.

**10–12 requests/minute:** L4/A10 with 2 parallel slots and `gemma3:4b` can handle
this; T4 will queue; CPU-only will not. If the real baseline is 1–2/min, a T4 is fine.

## Recommended server choice

If the government can choose:

- **Minimum for sub-5 s:** NVIDIA L4 (24 GB) or A10 (24 GB)
- **Comfortable:** A100 40 GB
- **Overkill for 10–12/min:** H100

Avoid a “basic” GPU with less than 8 GB VRAM: `gemma3:4b` fits, but throughput will
be closer to 10–20 s. 128 GB RAM is useful for CPU fallback and large models, but it
does not replace GPU compute for low latency.

## Model licensing note

Llama, Gemma and Qwen each have their own licence/usage terms. Gemma and Qwen2.5 are
generally permissive, but the government operator should review the chosen model's
licence before deployment. 32B/72B are not needed for a 10–12/min triage workload;
`gemma3:4b`/`qwen2.5:7b` is the practical range.
