#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
PORT="${PORT:-3000}"
DIST_DIR="$PROJECT_DIR/dist"
DEPLOYMENT_FILE="/home/runner/work/_temp/omgithub-web/deployment-output.json"

# Keep timing visible for each startup/build operation.
timed() { /usr/bin/time -p "$@"; }
timed mkdir -p "$DIST_DIR"
timed bash -n "$PROJECT_DIR/start.sh"

if [[ -f "$PROJECT_DIR/package.json" ]]; then
  if [[ -f "$PROJECT_DIR/package-lock.json" || -f "$PROJECT_DIR/npm-shrinkwrap.json" ]]; then
    timed npm ci --no-audit --no-fund
  else
    timed npm install --no-audit --no-fund
  fi
  if timed node -e 'const p=require(process.argv[1]); process.exit(p.scripts?.build ? 0 : 1)' "$PROJECT_DIR/package.json"; then
    timed npm run build
  fi
fi

# Normalize common static build layouts into the deployment directory.
if [[ ! -f "$DIST_DIR/index.html" ]]; then
  for candidate in "$PROJECT_DIR/build" "$PROJECT_DIR/out" "$PROJECT_DIR/public"; do
    if [[ -f "$candidate/index.html" && "$candidate" != "$DIST_DIR" ]]; then
      timed cp -a "$candidate/." "$DIST_DIR/"
      break
    fi
  done
fi
if [[ ! -f "$DIST_DIR/index.html" && -f "$PROJECT_DIR/index.html" ]]; then
  timed find "$PROJECT_DIR" -mindepth 1 -maxdepth 1 \
    ! -name dist ! -name node_modules ! -name .git -exec cp -a {} "$DIST_DIR/" \;
fi

# Keep the deployment endpoint usable even in an uninitialized workspace. This
# diagnostic page is only generated when no built or source index exists.
if [[ ! -f "$DIST_DIR/index.html" ]]; then
  timed node --input-type=module - "$DIST_DIR/index.html" <<'NODE'
import { writeFileSync } from 'node:fs'
const target = process.argv[2]
writeFileSync(target, `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Snowbound Grand Prix</title><style>*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;background:radial-gradient(ellipse at 50% 110%,#244c69,#102839 60%,#091b29);color:#f4f8fa;font:16px/1.5 system-ui,sans-serif}.card{width:min(92vw,760px);padding:clamp(28px,7vw,64px);border:1px solid #ffffff30;border-radius:28px;background:#0d2638cc;box-shadow:0 28px 90px #0007}p{color:#b9d1df}.eyebrow{letter-spacing:.2em;text-transform:uppercase;color:#9ed9e9;font-size:.75rem;font-weight:700}h1{font-size:clamp(2.4rem,8vw,5rem);line-height:.98;margin:.5rem 0 1rem}.badge{display:inline-block;padding:8px 13px;border-radius:99px;background:#813f3c;color:#ffe3d9;font-size:.85rem}.snow{position:fixed;inset:0;pointer-events:none;background-image:radial-gradient(#fff9 1px,transparent 1.5px),radial-gradient(#fff7 1px,transparent 1.5px);background-size:73px 73px,117px 117px;background-position:0 0,30px 48px;opacity:.25}</style></head><body><div class="snow"></div><main class="card"><div class="eyebrow">Winter motorsport · Pit lane open</div><h1>Snowbound<br>Grand Prix</h1><p>The static preview server is running, but this workspace has no application entry point or build output yet. Add the game source and restart to replace this setup diagnostic.</p><span class="badge">Application source not found</span></main></body></html>`)
NODE
fi

timed mkdir -p "$(dirname "$DEPLOYMENT_FILE")"
timed node --input-type=module - "$PROJECT_DIR" "$DIST_DIR" "$DEPLOYMENT_FILE" <<'NODE'
import { writeFileSync } from 'node:fs'
const [project, directory, output] = process.argv.slice(2)
writeFileSync(output, JSON.stringify({ project, directory }, null, 2) + '\n')
NODE

# A small Node static server avoids requiring a framework-specific preview
# command. It stays in the foreground for the controller-owned tmux session.
exec node --input-type=module - "$DIST_DIR" "$PORT" <<'NODE'
import { createReadStream, existsSync, statSync } from 'node:fs'
import { createServer } from 'node:http'
import { extname, join, normalize, resolve, sep } from 'node:path'
const root = resolve(process.argv[2])
const port = Number(process.argv[3])
const types = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.json': 'application/json; charset=utf-8', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.webp': 'image/webp', '.ico': 'image/x-icon', '.woff': 'font/woff', '.woff2': 'font/woff2' }
const server = createServer((req, res) => {
  let pathname
  try { pathname = decodeURIComponent(new URL(req.url, 'http://localhost').pathname) } catch { res.writeHead(400).end('Bad request'); return }
  const relative = normalize(pathname).replace(/^([/\\])+/, '')
  let file = resolve(join(root, relative))
  if (file !== root && !file.startsWith(root + sep)) { res.writeHead(403).end('Forbidden'); return }
  if (existsSync(file) && statSync(file).isDirectory()) file = join(file, 'index.html')
  if (!existsSync(file) || !statSync(file).isFile()) file = join(root, 'index.html')
  res.writeHead(200, { 'content-type': types[extname(file).toLowerCase()] || 'application/octet-stream', 'cache-control': 'no-store' })
  createReadStream(file).pipe(res)
})
server.listen(port, '0.0.0.0', () => console.log(`Serving ${root} on port ${port}`))
NODE
