// Данные профиля Monitor: курсы и погода. Чистые функции разбора — для node --test.
// Источники бесплатные, без ключей и без личных данных в запросах:
//   BTC:    https://api.coinbase.com/v2/prices/BTC-USD/spot
//   Валюты: https://open.er-api.com/v6/latest/USD
//   Погода: https://api.open-meteo.com/v1/forecast (координаты из config/settings.json)

export const SOURCES = {
  btc: 'https://api.coinbase.com/v2/prices/BTC-USD/spot',
  fx: 'https://open.er-api.com/v6/latest/USD',
  weather: (lat, lon) => `https://api.open-meteo.com/v1/forecast?latitude=${lat}&longitude=${lon}&current=temperature_2m,weather_code,is_day`,
};

const num = (x) => (x == null || x === '' || !Number.isFinite(Number(x)) ? null : Number(x));

export function parseBtc(j) {
  const v = num(j?.data?.amount);
  return v != null && j?.data?.currency === 'USD' ? v : null;
}

export function parseFx(j) {
  if (j?.result !== 'success' || j?.base_code !== 'USD') return null;
  const r = j.rates ?? {};
  const out = { usdRub: num(r.RUB), usdThb: num(r.THB) };
  return out.usdRub == null && out.usdThb == null ? null : out;
}

export function parseWeather(j) {
  const t = num(j?.current?.temperature_2m);
  if (t == null) return null;
  return { tempC: t, code: num(j?.current?.weather_code), isDay: num(j?.current?.is_day) };
}

// Формат для Touch Bar.
export function formatBtc(v) {
  if (v == null) return 'N/A';
  return v >= 1000 ? `$${(v / 1000).toFixed(1)}K` : `$${v.toFixed(0)}`;
}
export function formatRate(v) {
  if (v == null) return 'N/A';
  return v >= 100 ? v.toFixed(1) : v.toFixed(2);
}
export function formatTemp(t) {
  if (t == null) return 'N/A';
  const r = Math.round(t);
  return `${r === 0 ? 0 : r}°`;
}

// Результат опроса: успех заменяет значение, ошибка оставляет прошлое и ставит error.
export function mergeField(prev, value, now) {
  if (value != null) return { value, fetchedAt: new Date(now).toISOString(), error: null };
  return { ...(prev ?? { value: null, fetchedAt: null }), error: 'fetch_failed', errorAt: new Date(now).toISOString() };
}
