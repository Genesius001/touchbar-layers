# TouchBar Layers

[English](README.md) · Русский

Свои раскладки Touch Bar для MacBook Pro (macOS 15, Apple Silicon). Переключение — зажать Fn и выбрать кнопку.

| Кнопка Fn | Что на Touch Bar |
|---|---|
| 🤖 AI | остаток лимитов Codex и Claude: проценты, полоска, время до сброса, цвет |
| 📊 Status | BTC, USD/RUB, USD/THB · VPN, свободное место на диске, батарея (только от батареи) · температура, погода, время |
| ⚙️ System Controls | штатная полоса macOS: яркость, звук, музыка |
| 📱 Native | штатные кнопки текущего приложения |
| 📅 Apps | значки приложений, нажатие открывает приложение |

## Установка

Нужны: Node.js в `~/.local/node` (или путь в `TBL_NODE`), Xcode или Command Line Tools.

```bash
./scripts/install.sh
```

Повторный запуск обновляет программу и ничего не ломает. Если появились новые кнопки Fn, их один раз включают вручную:
Системные настройки → Основные → Объекты входа и расширения → Расширения → Быстрые действия → Touch Bar.

Для лимитов Claude нужно один раз войти в Claude Code в Терминале: `~/.local/bin/claude`.

## Полный откат

```bash
./scripts/uninstall.sh --dry-run   # показать, что будет сделано
./scripts/uninstall.sh             # удалить
```

Откат возвращает исходные настройки Touch Bar и Fn, удаляет кнопки Fn, фоновые процессы, приложение, настройки, кэш, журналы,
строку состояния Claude Code и команду `claude`. Не трогает Node.js, вход в Claude Code и разрешение на геолокацию
(его можно снять в Системных настройках → Конфиденциальность и безопасность → Службы геолокации).

## Как это устроено

- `TouchBarLayers.app` (Swift) рисует раскладки через закрытый API Touch Bar и переключает штатные режимы.
- `ai-quota.mjs` (Node) раз в 5 минут собирает Codex (через `codex app-server`), курсы и погоду. Пишет кэш в `~/Library/Caches/touchbar-layers`.
- Claude: раз в 10 минут `scripts/claude-probe.py` задаёт Claude Code вопрос в одну букву моделью haiku, строка состояния
  (`scripts/claude-statusline.mjs`) сохраняет только проценты и время сброса. Связку ключей и токены программа не трогает.
- Настройки: `~/Library/Application Support/touchbar-layers/` (`profiles.json`, `settings.json`).
- Журнал решений: `docs/STATUS.md`, `docs/DECISIONS.md`. Тесты: `~/.local/node/bin/node --test test/`.
