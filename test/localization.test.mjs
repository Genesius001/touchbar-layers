import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readdirSync } from 'node:fs';

const dir = new URL('../app/Resources/', import.meta.url).pathname;
const read = (lang, file) => JSON.parse(execFileSync('/usr/bin/plutil', ['-convert', 'json', '-o', '-', `${dir}${lang}/${file}.strings`]));

test('every language has the same keys as English and no empty text', () => {
  const langs = readdirSync(dir).filter((f) => f.endsWith('.lproj'));
  assert.equal(langs.length, 25);
  for (const file of ['Localizable', 'InfoPlist', 'Installer']) {
    const keys = Object.keys(read('en.lproj', file)).sort();
    for (const lang of langs) {
      const s = read(lang, file);
      assert.deepEqual(Object.keys(s).sort(), keys, `${lang}/${file}`);
      // The scripts fill these in with printf: a missing or extra % breaks the message.
      const en = read('en.lproj', file);
      for (const k of keys) assert.equal(s[k].split('%').length, en[k].split('%').length, `${lang}/${file}/${k}`);
      assert.ok(Object.values(s).every((v) => v.trim()), `${lang}/${file}`);
    }
  }
});
