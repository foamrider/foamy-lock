const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const { test } = require('node:test')
const Layout = require('../Layout.js')

// The catalog IPC and Lock Studio's preset menu show
// previews/presets/<name>.png for each selectable preset
// (tests/harness.sh thumbnails makes them). The pixels are compared on the
// Omarchy host only, by `tests/harness.sh thumbnails --check` in
// tests/suite.sh (not with --ci): offscreen rendering differs across Qt and
// font versions.
const dir = path.join(__dirname, '..', 'previews', 'presets')
const SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])

test('every selectable preset has a 480 x 270 PNG thumbnail', () => {
  for (const name of Layout.SELECTABLE_PRESETS) {
    const file = path.join(dir, name + '.png')
    assert.ok(fs.existsSync(file), `${name}: no previews/presets/${name}.png`)
    const head = fs.readFileSync(file).subarray(0, 24)
    assert.ok(head.length === 24 && head.subarray(0, 8).equals(SIGNATURE), `${name}: not a PNG file`)
    assert.equal(head.toString('latin1', 12, 16), 'IHDR', `${name}: no IHDR chunk first`)
    assert.deepEqual([head.readUInt32BE(16), head.readUInt32BE(20)], [480, 270], `${name}: thumbnail size`)
  }
})

test('no thumbnail is left for a preset that can no longer be chosen', () => {
  const stale = fs.readdirSync(dir).filter(file => file.endsWith('.png')
    && !Layout.SELECTABLE_PRESETS.includes(file.slice(0, -'.png'.length)))
  assert.deepEqual(stale, [])
})
