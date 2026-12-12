#!/usr/bin/env bash
# ==============================================================================
# ModelMe — Full Stack Service Launcher
# ==============================================================================
# Starts:
#   1. MongoDB (Port 27017)
#   2. FastAPI Reconstruction Engine (Port 8000)
#   3. Express API Gateway (Port 3001)
#   4. Vite React Frontend (Port 3000)
# ==============================================================================

set -Eeuo pipefail
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_ROOT"

die() {
  echo "ERROR: $*" >&2
  exit 1
}

# Use the documented Python 3.12 environment, while accepting the older
# .venv path for existing checkouts.
PYTHON="$PROJECT_ROOT/.venv312/bin/python"
if [[ ! -x "$PYTHON" ]]; then
  PYTHON="$PROJECT_ROOT/.venv/bin/python"
fi
[[ -x "$PYTHON" ]] || die "Python environment not found. Set it up with: python3.12 -m venv .venv312 && ./.venv312/bin/pip install -r backend/requirements.lock.txt"
"$PYTHON" -c 'import fastapi, uvicorn' >/dev/null 2>&1 || die "FastAPI dependencies are missing. Run: ./.venv312/bin/pip install -r backend/requirements.lock.txt"

command -v node >/dev/null 2>&1 || die "Node.js is required."
command -v npm >/dev/null 2>&1 || die "npm is required."
command -v nc >/dev/null 2>&1 || die "nc is required."
[[ -x "$PROJECT_ROOT/frontend/node_modules/.bin/vite" ]] || die "Frontend dependencies are missing. Run: (cd frontend && npm ci)"
node --input-type=module -e "import('./services/api/node_modules/express/index.js')" >/dev/null 2>&1 || die "Express API dependencies are missing. Run: (cd services/api && npm ci)"

FASTAPI_PID=""
EXPRESS_PID=""
VITE_PID=""
MONGO_PID=""

# Graceful cleanup on interrupt or startup failure. Keep MongoDB running when
# it was already active before this script started.
cleanup() {
  local status=$?
  trap - EXIT INT TERM
  echo ""
  echo "Shutting down ModelMe services..."
  local pids=()
  [[ -z "$FASTAPI_PID" ]] || pids+=("$FASTAPI_PID")
  [[ -z "$EXPRESS_PID" ]] || pids+=("$EXPRESS_PID")
  [[ -z "$VITE_PID" ]] || pids+=("$VITE_PID")
  [[ -z "$MONGO_PID" ]] || pids+=("$MONGO_PID")
  if ((${#pids[@]})); then
    kill -TERM "${pids[@]}" 2>/dev/null || true
    wait "${pids[@]}" 2>/dev/null || true
  fi
  echo "All services stopped."
  exit "$status"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

wait_for_service() {
  local name="$1" pid="$2" port="$3"
  for _ in {1..10}; do
    if nc -z 127.0.0.1 "$port" 2>/dev/null; then
      echo "✓ $name is online (PID: $pid)."
      return 0
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
      die "$name exited during startup. See the error above."
    fi
    sleep 1
  done
  die "$name did not listen on 127.0.0.1:$port within 10 seconds."
}

echo "=== [1/4] Checking MongoDB (Port 27017) ==="
if ! nc -z 127.0.0.1 27017 2>/dev/null; then
  echo "Starting MongoDB with workspace storage..."
  mkdir -p "$PROJECT_ROOT/storage/mongodb_data"
  MONGOD="$(command -v mongod || true)"
  [[ -n "$MONGOD" ]] || [[ ! -x /opt/homebrew/bin/mongod ]] || MONGOD=/opt/homebrew/bin/mongod
  [[ -n "$MONGOD" ]] || die "mongod was not found. Install MongoDB or start it on port 27017."
  "$MONGOD" \
    --dbpath "$PROJECT_ROOT/storage/mongodb_data" \
    --logpath "$PROJECT_ROOT/storage/mongodb.log" \
    --bind_ip 127.0.0.1 \
    --logappend &
  MONGO_PID=$!
  wait_for_service "MongoDB" "$MONGO_PID" 27017
else
  echo "✓ MongoDB is online."
fi

echo "=== [2/4] Starting FastAPI Reconstruction Service (Port 8000) ==="
"$PYTHON" -m uvicorn backend.main:app --host 127.0.0.1 --port 8000 &
FASTAPI_PID=$!
wait_for_service "FastAPI service" "$FASTAPI_PID" 8000

echo "=== [3/4] Starting Express API Gateway (Port 3001) ==="
(cd "$PROJECT_ROOT/services/api" && node --env-file-if-exists=../../.env src/server.js) &
EXPRESS_PID=$!
wait_for_service "Express API gateway" "$EXPRESS_PID" 3001

echo "=== [4/4] Starting React / Three.js Frontend (Port 3000) ==="
(cd "$PROJECT_ROOT/frontend" && npm run dev -- --host 127.0.0.1) &
VITE_PID=$!
wait_for_service "Vite dev server" "$VITE_PID" 3000

echo ""
echo "===================================================================="
echo "  🎉 ModelMe Human Reconstruction Engine is RUNNING!"
echo "===================================================================="
echo "  👉 Web Interface:  http://localhost:3000"
echo "  👉 API Gateway:    http://localhost:3001"
echo "  👉 FastAPI Engine: http://localhost:8000"
echo "===================================================================="
echo "Press CTRL+C to stop all services."
echo ""

wait

