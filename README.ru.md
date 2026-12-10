# TouchBar Layers

[English](README.md) · Русский

**Лимиты ChatGPT Codex и Claude прямо на Touch Bar вашего MacBook.** Сколько осталось и когда сбросится видно одним взглядом. Штатный Touch Bar остаётся как есть, а кнопка TBL в Control Strip открывает ещё слои: статус и приложения. macOS 15, Apple Silicon.

Нажатие TBL открывает панель, следующие нажатия меняют слои по кругу: AI → Status → Apps → AI. Обычный Touch Bar возвращает только крестик (или пункт «Обычный» в строке меню); слой можно открыть и из строки меню. Язык берётся из системы (25 языков), другой можно выбрать в пункте «Язык» в строке меню. Приложение всегда запускается в обычном режиме.

![Штатный Touch Bar с кнопкой TBL рядом с яркостью и звуком](docs/screens/normal.png)

| Слой | Что на Touch Bar |
|---|---|
| 🤖 AI | доступные инструменты (Claude, Codex): один показан сразу со своими лимитами, если их несколько, видны значки, нажатие на значок открывает лимиты рядом (проценты, полоска, время до сброса, цвет); нажатие на лимиты открывает приложение |
| 📊 Status | курсы на ваш выбор (по умолчанию BTC и EUR/USD) · VPN, свободное место на диске, батарея (только от батареи) · температура, погода, время |
| 📅 Apps | значки приложений, нажатие открывает приложение |


![TouchBar Layers на MacBook Pro: лимиты Codex и Claude на Touch Bar](docs/screens/touchbar-photo-wide.jpg)

## Установка

Нужны: Node.js 18+ (с nodejs.org, Homebrew или любой в `PATH`; либо путь в `TBL_NODE`) и Command Line Tools (`xcode-select --install`).

Готовая сборка из последнего релиза, без компиляции:

```bash
cd ~/Downloads
curl -fLO https://github.com/Genesius001/touchbar-layers/releases/latest/download/touchbar-layers.zip
unzip -oq touchbar-layers.zip && cd touchbar-layers && ./scripts/install.sh
```

Приложение подписано ad‑hoc, но не заверено Apple: если скачать архив браузером, macOS может не дать его запустить, поэтому скачивайте командой выше. Из исходников: `git clone https://github.com/Genesius001/touchbar-layers.git && cd touchbar-layers && ./scripts/install.sh`.

Повторный запуск обновляет программу и не трогает вашу раскладку `profiles.json` и настройки (`--reset-profiles` вернёт стандартную раскладку). Если кнопки TBL нет в Control Strip, проверьте: Системные настройки → Клавиатура → Настройки Touch Bar → Показывать Control Strip.

Если стояла старая версия (с кнопками Fn), при первой установке настройки Touch Bar один раз возвращаются, а её быстрые действия удаляются (чужие остаются). Чтобы вернувшиеся настройки подействовали, выполните `sudo pkill TouchBarServer` (скрипт сам `sudo` не запускает).

Для лимитов Claude один раз выполните в Терминале `cd ~/Library/Application\ Support/touchbar-layers/probe && ~/.local/bin/claude`, войдите в подписку, если попросит, ответьте «Yes, I trust this folder» (это пустая служебная папка для проверок) и наберите `/exit`. Сама программа на этот вопрос не отвечает. Лимиты приходят только для подписок Claude Pro и Max. Каждая проверка — настоящий короткий запрос, около 144 в сутки, это малая часть лимита.

Погода: при автоопределении места координаты, округлённые до 0,1° (около 11 км), отправляются в Open‑Meteo. Если выключить `location.auto`, отправляются координаты города из `settings.json`. Чтобы не отправлять ничего, уберите плитки погоды из слоя Status.

## Настройка слоёв

Свои копии лежат в `~/Library/Application Support/touchbar-layers/`, обновления не затирают то, что вы изменили. В `profiles.json` курсы задаются плитками `value`: `"source": "crypto:ETH"` (цена монеты в долларах), `"source": "fx:EUR/USD"` (любая пара валют). Приложения, которых нет на Маке, пропускаются. Температура и время показываются в формате системы. Слой AI задаётся одной плиткой `tools`; прежние `quota` и `appIcon` тоже работают. После правки закройте слой и откройте его снова из обычного режима. Подробнее с примерами в английском README.

## Полный откат

```bash
./scripts/uninstall.sh --dry-run   # показать, что будет сделано
./scripts/uninstall.sh             # удалить
```

Откат удаляет фоновые процессы, приложение, настройки, кэш, журналы,
строку состояния Claude Code и команду `claude`. Не трогает Node.js, вход в Claude Code и разрешение на геолокацию
(его можно снять в Системных настройках → Конфиденциальность и безопасность → Службы геолокации).

## Как это устроено

- `TouchBarLayers.app` (Swift) добавляет кнопку TBL в Control Strip и рисует слои через закрытый API Touch Bar. Настройки macOS для Touch Bar и Fn не меняет.
- `ai-quota.mjs` (Node) раз в 5 минут собирает Codex (через `codex app-server`), курсы и погоду. Пишет кэш в `~/Library/Caches/touchbar-layers`.
- Claude: раз в 10 минут `scripts/claude-probe.py` задаёт Claude Code вопрос в одну букву моделью haiku, строка состояния
  (`scripts/claude-statusline.mjs`) сохраняет только проценты и время сброса. Связку ключей и токены программа не трогает.
- Настройки: `~/Library/Application Support/touchbar-layers/` (`profiles.json`, `settings.json`).
- Тесты: `~/.local/node/bin/node --test test/*.test.mjs`.
