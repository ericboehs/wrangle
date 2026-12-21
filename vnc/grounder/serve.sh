#!/bin/sh
# Start the local mlx-vlm grounder server for `wrangle vnc ground`.
# Usage: ./serve.sh [extra mlx_vlm.server flags...]
# Env: WRANGLE_VNC_GROUNDER_MODEL (default mlx-community/Holo-3.1-4B-4bit),
#      MLX_VLM_HOST (default 127.0.0.1), MLX_VLM_PORT (default 8090),
#      MLX_VLM_VENV (default .venv next to this script), HF_HOME (passed through).
set -eu

dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
venv=${MLX_VLM_VENV:-"$dir/.venv"}
model=${WRANGLE_VNC_GROUNDER_MODEL:-mlx-community/Holo-3.1-4B-4bit}
host=${MLX_VLM_HOST:-127.0.0.1}
port=${MLX_VLM_PORT:-8090}

if [ ! -x "$venv/bin/mlx_vlm.server" ]; then
  echo "serve.sh: $venv/bin/mlx_vlm.server not found; create the venv with: uv venv && uv pip install --python .venv/bin/python mlx-vlm" >&2
  exit 1
fi

exec "$venv/bin/mlx_vlm.server" --model "$model" --host "$host" --port "$port" "$@"
