#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to the evidence output directory}"

# Time each shell operation; the capture runner also reports timings for browser
# launch, navigation, rendering, screenshots, and browser cleanup.
timed() { /usr/bin/time -p "$@"; }
timed mkdir -p "$CAPTURE_DIR"
timed bash -n "$PROJECT_DIR/capture.sh"
timed node --input-type=module - "$CAPTURE_URL" "$CAPTURE_DIR" <<'NODE'
import { createRequire } from 'node:module'
import { readFileSync, mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { performance } from 'node:perf_hooks'

const [url, output] = process.argv.slice(2)
const timed = async (label, action) => {
  const start = performance.now()
  try { return await action() }
  finally { console.log(`timing ${label}: real ${((performance.now() - start) / 1000).toFixed(3)}s`) }
}
const transient = error => Object.assign(error, { exitCode: 75 })
const isTemporaryNavigation = error => /timeout|net::ERR_|ECONN|ENOTFOUND|EAI_AGAIN|socket|browser.*closed|target.*closed/i.test(String(error?.message || error))
const runtime = join(process.env.HOME || '', '.local/share/omgithub-playwright')
const require = createRequire(join(runtime, 'package.json'))
let browser
let exitCode = 1
try {
  if (!url || !output) throw new Error('CAPTURE_URL and CAPTURE_DIR are required.')
  const target = new URL(url)
  if (!['http:', 'https:'].includes(target.protocol)) throw new Error('CAPTURE_URL must use HTTP or HTTPS.')
  mkdirSync(output, { recursive: true })
  const config = JSON.parse(readFileSync(join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'))
  if (process.platform === 'linux') process.env.DISPLAY ||= ':' + readFileSync(join(runtime, 'display'), 'utf8').trim()
  const { chromium } = require('playwright')
  browser = await timed('browser launch', () => chromium.launch({ ...config.browser.launchOptions, timeout: 30000 }).catch(error => { throw transient(error) }))

  for (const [name, width, height] of [['desktop', 1280, 800], ['mobile', 390, 844]]) {
    const page = await timed(`${name} page setup`, () => browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1 }).catch(error => { throw transient(error) }))
    page.setDefaultTimeout(30000)
    const pageErrors = []
    page.on('pageerror', error => { pageErrors.push(error.message); console.error(`page error (${name}): ${error.message}`) })
    let response
    try {
      response = await timed(`${name} navigation`, () => page.goto(url, { waitUntil: 'domcontentloaded', timeout: 45000 }))
    } catch (error) {
      if (isTemporaryNavigation(error)) throw transient(error)
      throw error
    }
    if (!response?.ok()) {
      const status = response?.status()
      throw Object.assign(new Error(`Preview returned HTTP ${status ?? 'no response'} for ${url}`), {
        exitCode: !response || [408, 429, 500, 502, 503, 504].includes(status) ? 75 : 1
      })
    }
    await timed(`${name} rendered content wait`, async () => {
      await page.locator('body').waitFor({ state: 'visible' })
      await page.waitForFunction(() => document.readyState !== 'loading' && document.body && document.body.innerText.trim().length > 0, { timeout: 30000 })
      await page.evaluate(() => document.fonts?.ready)
      await page.waitForTimeout(400)
    })
    const content = await page.locator('body').innerText()
    if (!content.trim()) throw new Error(`${name} page rendered no visible text.`)
    if (pageErrors.length) throw new Error(`${name} page raised runtime errors: ${pageErrors.join('; ')}`)
    const filename = join(output, `final-${name}.png`)
    await timed(`${name} screenshot`, () => page.screenshot({ path: filename, fullPage: false, animations: 'disabled', timeout: 30000 }).catch(error => {
      if (isTemporaryNavigation(error) || !browser?.isConnected()) throw transient(error)
      throw error
    }))
    console.log(`Saved ${filename} (${width}x${height}) from ${url}`)
    await page.close()
  }
  exitCode = 0
} catch (error) {
  console.error(error)
  exitCode = error.exitCode || 1
} finally {
  if (browser) {
    try { await timed('browser close', () => browser.close()) }
    catch (error) { console.error(error); if (!exitCode) exitCode = 75 }
  }
}
process.exitCode = exitCode
NODE
