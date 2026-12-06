const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');
const I = require('./i18n.cjs');
const Layout = require('../Layout.js');

const root = path.join(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const qmlFiles = dir => fs.readdirSync(path.join(root, dir)).filter(name => name.endsWith('.qml')).map(name => path.join(dir, name));
const tokens = s => [...s.matchAll(/%[1-9][0-9]*|\{\w+\}/g)].map(m => m[0]).sort();
// A catalog value: a string, or plural forms ({one, other}).
const forms = value => typeof value === 'string' ? [value] : Object.values(value);

test('every catalog key has its Norwegian twin with the same placeholders', () => {
  for (const [key, value] of Object.entries(I.en)) {
    assert.ok(Object.hasOwn(I.no, key), `no translation: ${key}`);
    assert.equal(typeof I.no[key], typeof value, key);
    for (const form of [...forms(value), ...forms(I.no[key])]) assert.ok(form.length > 0, `empty text: ${key}`);
    for (const form of forms(I.no[key])) assert.deepEqual(tokens(form), tokens(forms(value)[0]), `placeholders differ: ${key}`);
    // The lock's strings are keyed by their English text; Lock Studio's
    // (studio/) by `studio.*` keys.
    if (!key.startsWith('studio.')) assert.equal(value, key, `English source key: ${key}`);
  }
  for (const key of Object.keys(I.no)) assert.ok(Object.hasOwn(I.en, key), `only in no.json: ${key}`);
});

test('every literal studio key the Studio QML uses is in the catalogs', () => {
  for (const file of qmlFiles('studio')) {
    const qml = read(file);
    // A key built with "+" is covered by the next test.
    for (const match of qml.matchAll(/FoamyI18n\.tn?\("(studio\.[^"]+)"(?!\s*\+)/g)) assert.ok(Object.hasOwn(I.en, match[1]), `${file}: ${match[1]}`);
    assert.ok(!/FoamyI18n\.tn?\("(?!studio\.)/.test(qml), `${file}: studio strings use studio.* keys`);
  }
});

// Keys the app builds from the lock's names (modules, zones, styles,
// presets, sources).
const built = [...Layout.ELEMENTS.map(n => 'module.' + n), ...Layout.ZONES.map(z => 'zone.' + z),
  ...[...new Set(Object.values(Layout.STYLES).flat())].map(s => 'style.' + s), ...Layout.SELECTABLE_PRESETS.map(p => 'preset.' + p),
  ...Layout.BACKGROUND_SOURCES.map(s => 'source.' + s), ...Layout.SCREENS.map(s => 'screens.' + s),
  // The background page's choices (Draft.SOURCE_CHOICES) and colour swatches (ScenePage.qml).
  ...['omarchy', 'picture', 'color', 'animation'].map(s => 'source.' + s), ...Layout.THEME_COLORS.map(c => 'color.' + c),
  ...['move', 'nudge', 'zone', 'scale', 'hide', 'show', 'select', 'free', 'axis', 'undo', 'redo', 'panes', 'help', 'quit'].flatMap(k => ['key.' + k, 'key.' + k + '.keys']),
  ...['password-overlap', 'password-covered', 'password-offscreen', 'password-high', 'password-missing', 'element-offscreen', 'element-overlap'].map(c => 'problem.' + c),
  ...Layout.SHAPE_TEMPLATES.map(d => 'decor.' + d), ...Layout.GLASS_TINTS.map(t => 'tint.' + t),
  ...['NO_SESSION_BUS', 'PORTAL_UNAVAILABLE', 'PORTAL_FAILED', 'UNSUPPORTED'].map(c => 'pick.' + c),
  // Apply and Preview results (StudioWindow.resultText).
  ...['invalid-json', 'unsupported', 'no-entry', 'unexpected', 'not-ready', 'not-running', 'target-not-found', 'function-not-found',
    'no-omarchy-shell', 'failed', 'locked.apply', 'locked.preview', 'write-failed', 'full', 'too-large', 'unknown-preset',
    'not-responding.preset'].map(r => 'result.' + r),
  // The tips (Tips.qml).
  ...['mugshot', 'drag', 'keys'].map(t => 'tip.' + t),
  // Each element's own keys (Inspector.qml): their values, and the status items.
  ...Layout.ELEMENT_OPTIONS.password.reveal.values.map(v => 'reveal.' + v),
  ...Layout.ELEMENT_OPTIONS.password.mask.values.map(v => 'mask.' + v),
  ...Layout.ELEMENT_OPTIONS.password.hint.values.map(v => 'hintTone.' + v),
  ...Layout.ELEMENT_OPTIONS.password.textAlign.values.map(v => 'textAlign.' + v),
  ...['zone', ...Layout.ALIGNS].map(a => 'align.' + a),
  ...['width', 'height', 'textSize'].map(k => 'field.' + k),
  ...Layout.ELEMENT_OPTIONS.weather.details.values.map(v => 'details.' + v),
  ...Layout.STATUS_ITEMS.map(i => 'item.' + i),
  // Cover art (Inspector.qml): each mode's name and note.
  ...[...require('../Model.js').COVER_ART_MODES, 'custom'].flatMap(m => ['coverArt.' + m, 'coverArt.note.' + m]),
  // The video card (ScenePage.qml): the motions, the limits, problems and failures it names.
  ...Layout.MOTIONS.map(m => 'motion.' + m),
  ...['input-too-large', 'input-too-wide'].map(c => 'video.limit.' + c),
  ...['decode-failed', 'unsupported-format', 'video-missing', 'decoder-unavailable'].map(c => 'video.problem.' + c),
  ...['busy', 'job-timeout', 'output-too-large'].map(c => 'video.failed.' + c),
  // The login screen (LoginSection.qml, StudioWindow.loginCopyBody): states, reasons, results, what is left out.
  'login.detail.legacy',
  ...['not-installed', 'current', 'outdated', 'installed'].map(s => 'login.greetd.' + s),
  ...['checking', 'error', 'greetd', 'not-installed', 'current', 'outdated', 'installed', 'overridden', 'broken'].flatMap(s => ['login.detail.' + s, ...(s === 'overridden' ? [] : ['login.state.' + s])]),
  ...['timeout', 'start-failed', 'unexpected', 'not-possible', 'BACKGROUND_MISSING', 'NOT_OURS', 'BUNDLE_INVALID',
    'NO_RUNTIME_DIR', 'BUSY', 'TIMEOUT', 'IO', 'INVALID_REQUEST', 'INVALID_STAGE', 'INTERNAL', 'ROLLBACK_FAILED', 'lock-status'].map(c => 'login.reason.' + c),
  ...['copy', 'restore'].flatMap(a => ['done', 'unconfirmed', 'failed', 'failedNothing'].map(r => `login.result.${a}.${r}`)),
  ...['cancelled', 'denied'].map(r => 'login.result.' + r),
  ...['media', 'weather', 'status', 'system', 'video', 'fingerprint'].map(k => 'login.leftOut.' + k)];

test('every studio key built from the lock\'s tables is in the catalogs', () => {
  for (const key of built) assert.ok(Object.hasOwn(I.en, 'studio.' + key), `studio.${key}`);
});

test('removal confirmations and outcomes name the selected display manager', () => {
  for (const language of ['en', 'no']) {
    assert.notEqual(I.text('studio.login.result.copy.done', language), I.text('studio.login.greetd.current', language));
    for (const backend of ['SDDM', 'greetd']) {
      const directory = backend === 'SDDM' ? '/usr/share/sddm/themes' : '/var/lib';
      assert.ok(I.text('studio.login.reason.ROLLBACK_FAILED', language, directory).includes(directory));
      for (const key of ['ask.restore.title', 'result.cancelled', 'result.denied', 'result.restore.done', 'result.restore.filesLeft'])
        assert.ok(I.text('studio.login.' + key, language, backend).includes(backend), `${language} ${key} ${backend}`);
      for (const key of ['unconfirmed', 'failed', 'failedNothing']) {
        const text = I.text('studio.login.result.restore.' + key, language, ['IO', backend]);
        assert.ok(text.includes('IO') && text.includes(backend), text);
      }
    }
  }
});

// The shapes page (ScenePage.qml) and the shapes' advice (StudioWindow.problemText).
const shapeKeys = [...['around', 'aroundModule'].map(d => 'decor.' + d), ...Layout.SHAPE_KINDS.map(k => 'shape.kind.' + k),
  ...Layout.FRAME_STYLES.map(s => 'shape.style.' + s), ...Layout.SHAPE_EDGES.map(e => 'shape.edge.' + e),
  ...['zones', 'modules', 'none'].map(m => 'shape.wrap.' + m), ...Layout.SHAPE_FILLS.map(f => 'shape.fill.' + f),
  ...['none', ...Layout.SHAPE_BORDERS].map(b => 'shape.border.' + b), ...['min', 'max', 'fillPast'].map(b => 'shape.' + b),
  ...['shape-straddles', 'shape-outside-frame', 'frost-overlap', 'shape-empty'].map(c => 'problem.' + c)];

test('every shape key is in the catalogs', () => {
  for (const key of shapeKeys) assert.ok(Object.hasOwn(I.en, 'studio.' + key), `studio.${key}`);
});

test('every studio key in the catalogs is one Lock Studio asks for', () => {
  // A key is asked for when a Studio source names it in full, or when one of
  // the lists above builds it.
  const asked = new Set([...built, ...shapeKeys].map(key => 'studio.' + key));
  const sources = fs.readdirSync(path.join(root, 'studio')).filter(name => /\.(qml|js)$/.test(name)).map(name => path.join('studio', name));
  for (const file of sources) {
    for (const match of read(file).matchAll(/["'`](studio\.[\w.-]+)["'`]/g)) asked.add(match[1]);
  }
  for (const key of Object.keys(I.en).filter(key => key.startsWith('studio.'))) assert.ok(asked.has(key), `no Lock Studio source asks for: ${key}`);
});

// The context menu of the kit's text field asks its `translate` (FoamyI18n.t
// in Lock Studio's fields) for these English texts. The lock itself has no
// such field: its password field is the plugin's own.
const menuTexts = new Set([...read('kit/SafeTextField.qml').matchAll(/root\.translate\("((?:[^"\\]|\\.)*)"\)/g)].map(match => JSON.parse(`"${match[1]}"`)));

test('the text field menu in Lock Studio is in the catalogs', () => {
  assert.ok(menuTexts.size >= 6, `kit/SafeTextField.qml: expected at least 6 menu texts, found ${JSON.stringify([...menuTexts])}`);
  for (const text of menuTexts) {
    assert.ok(Object.hasOwn(I.en, text), `not in en.json: ${text}`);
    assert.ok(Object.hasOwn(I.no, text), `not in no.json: ${text}`);
  }
});

test('the lock\'s catalog texts are exactly the ones its QML asks for', () => {
  const elements = path.join(root, 'elements');
  const files = ['Service.qml', 'LockView.qml', 'Artwork.qml', ...qmlFiles('elements'),
    ...fs.readdirSync(elements, { withFileTypes: true }).filter(entry => entry.isDirectory()).flatMap(entry => qmlFiles(path.join('elements', entry.name))),
    ...qmlFiles('sddm')];
  const keys = new Map();
  const literal = text => JSON.parse(`"${text}"`);
  for (const file of files) {
    for (const match of read(file).matchAll(/FoamyI18n\.tn?\("((?:[^"\\]|\\.)*)"/g)) keys.set(literal(match[1]), file);
  }
  // A pattern that stops matching would leave nothing to check.
  assert.ok(keys.size >= 20, `only ${keys.size} literal keys found in the lock's QML`);
  // Any other call is one of the data paths checked below (the network
  // label, the paste error) or the failure message, which always shows as
  // "Authentication failed (%1)" (failedAttempts > 0 wherever it is set).
  const dataCalls = new Set(['view.networkLabel', 'status.view.networkLabel', 'field.pasteError', 'field.view.failureMessage']);
  for (const file of files) {
    for (const match of read(file).matchAll(/FoamyI18n\.tn?\(\s*([^"\s][^,)]*)/g)) {
      assert.ok(dataCalls.has(match[1].trim()), `${file}: FoamyI18n.t(${match[1]}) is not a literal this test reads`);
    }
  }
  // Texts that reach FoamyI18n.t() as data: the clipboard's failures
  // (PasswordElement.pasteError) and the network label (StatusElement).
  const data = [
    ['kit/FoamyClipboard.qml', /reader\.failed\("((?:[^"\\]|\\.)*)"\)/g, 3],
    ['LockView.qml', /\breturn "((?:[^"\\]|\\.)*)"/g, 4, /function networkStatusLabel\(\) \{[\s\S]*?\n {2}\}/],
  ];
  for (const [file, pattern, least, within] of data) {
    const source = within ? read(file).match(within)?.[0] ?? '' : read(file);
    const found = new Set([...source.matchAll(pattern)].map(match => literal(match[1])));
    assert.ok(found.size >= least, `${file}: expected at least ${least} texts, found ${JSON.stringify([...found])}`);
    for (const text of found) keys.set(text, file);
  }
  for (const [key, file] of keys) {
    assert.ok(!key.startsWith('studio.'), `${file}: the lock asks for a Lock Studio key: ${key}`);
    assert.ok(Object.hasOwn(I.en, key), `${file}: not in en.json: ${key}`);
    assert.ok(Object.hasOwn(I.no, key), `${file}: not in no.json: ${key}`);
  }
  // The other direction: a lock key that nothing above (or Studio's text
  // field menu) asks for is stale, unless kit/i18n-texts.json lists it for
  // a component the lock carries (foamy-kit.lock). The kit's check.sh asks
  // every catalog for those texts, even one the lock never shows
  // (FoamyNative's: Lock Studio has its own key for it).
  const carried = read('foamy-kit.lock').match(/^components (.+)$/m)?.[1].split(',') ?? [];
  const kitTexts = new Set(JSON.parse(read('kit/i18n-texts.json')).filter(entry => carried.includes(entry.component)).map(entry => entry.text));
  for (const key of Object.keys(I.en).filter(key => !key.startsWith('studio.'))) assert.ok(keys.has(key) || menuTexts.has(key) || kitTexts.has(key), `no lock QML asks for: ${key}`);
});

test('a key named like an Object member is not a translation', () => {
  assert.equal(I.text('constructor', 'no'), 'constructor');
});

// The check below reads Service.qml as text, because no test reaches the
// behavior yet. Its comment names what is missing; replace the check with a
// runtime test once that exists.

test('the avatar job keeps its outer timeout', () => {
  // The 10 s limit around the helper is a literal that the runtime harness
  // cannot shorten, so only this check sees it go.
  assert.match(read('Service.qml'), /\["timeout", "--kill-after=1s", "10s"\]\.concat\(FoamyNative\.command\(\s*FoamyNative\.localPath\(Qt\.resolvedUrl\("\."\)\), "foamy-lock-helper", \["artwork"\]\)\)/,
    'avatar helper is bounded');
});
