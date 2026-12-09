import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parseBtc, parseFx, parseWeather, formatBtc, formatRate, formatTemp, mergeField } from '../lib/monitor-core.mjs';

test('BTC: разбор и формат', () => {
  assert.equal(parseBtc({ data: { amount: '47352.8', currency: 'USD' } }), 47352.8);
  assert.equal(parseBtc({ data: { amount: 'x', currency: 'USD' } }), null);
  assert.equal(parseBtc(null), null);
  assert.equal(formatBtc(47352.8), '$47.4K');
  assert.equal(formatBtc(null), 'N/A');
});

test('валюты: только успешный ответ с базой USD', () => {
  assert.deepEqual(parseFx({ result: 'success', base_code: 'USD', rates: { RUB: 83.5, THB: 33.85 } }), { usdRub: 83.5, usdThb: 33.85 });
  assert.equal(parseFx({ result: 'error' }), null);
  assert.equal(parseFx({ result: 'success', base_code: 'EUR', rates: { RUB: 1 } }), null);
  assert.equal(formatRate(83.544), '83.54');
  assert.equal(formatRate(133.5), '133.5');
});

test('погода: разбор и формат', () => {
  assert.deepEqual(parseWeather({ current: { temperature_2m: 33.1, weather_code: 51, is_day: 1 } }), { tempC: 33.1, code: 51, isDay: 1 });
  assert.equal(parseWeather({ current: {} }), null);
  assert.equal(formatTemp(-0.4), '0°');
  assert.equal(formatTemp(29.6), '30°');
});

test('ошибка опроса оставляет прошлое значение, не обнуляет', () => {
  const ok = mergeField(null, 5, 0);
  const bad = mergeField(ok, null, 1000);
  assert.equal(bad.value, 5);
  assert.equal(bad.error, 'fetch_failed');
  assert.equal(mergeField(null, null, 0).value, null);
});
