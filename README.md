# OpenRW Widget

Виджет баланса [OpenRouter](https://openrouter.ai) для рабочего стола macOS.
Нативное приложение на Swift/AppKit, без зависимостей и без меню-бара.

<img src="docs/preview.png" width="720" alt="OpenRW Widget">

## Что умеет

- показывает остаток на балансе, траты за сегодня и за месяц;
- прогресс-бар «сколько осталось от пополненного», цвет зависит от запаса
  (зелёный → жёлтый ниже $5 → красный ниже $1);
- обновляется раз в 60 секунд, после сна Mac и по клику;
- тянет данные напрямую: `GET /api/v1/credits` и `GET /api/v1/key`;
- живёт на уровне чуть ниже обычных окон: видно на рабочем столе,
  полностью интерактивно, но не перекрывает работу;
- не показывает иконку в Dock и не занимает верхнюю панель;
- запоминает позицию, умеет запускаться при входе.

## Взаимодействие

| Действие | Что происходит |
|---|---|
| Наведение | подсветка рамки, усиление тени и свечения, точка превращается в кнопку обновления |
| Клик по карточке | обновить данные |
| Перетаскивание | переместить виджет (позиция сохраняется) |
| Правый клик | контекстное меню |

Правый клик → **Поверх всех окон**, если хочется видеть баланс даже
поверх развёрнутых приложений; **Скрывать при записи экрана** — если
не нужно светить балансом на демонстрации.

## Установка

Нужен только Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/bobolovesred/openrw-widget.git
cd openrw-widget
OPENROUTER_API_KEY=sk-or-v1-... ./install.sh
```

Скрипт соберёт приложение, положит его в `~/Applications`, запишет ключ
в `~/Library/Application Support/OpenRWWidget/config.json` (права `600`)
и включит автозапуск через LaunchAgent.

Без автозапуска можно просто собрать и открыть:

```bash
./build.sh
open "dist/OpenRouter Widget.app"
```

## Настройки

`~/Library/Application Support/OpenRWWidget/config.json`:

```json
{
  "apiKey": "sk-or-v1-...",
  "refreshSeconds": 60,
  "hideFromScreenCapture": false,
  "alwaysOnTop": false
}
```

| Ключ | Значение |
|---|---|
| `apiKey` | ключ OpenRouter |
| `refreshSeconds` | период обновления, 15…3600 |
| `hideFromScreenCapture` | исключить окно из скриншотов и шаринга |
| `alwaysOnTop` | держать поверх всех окон |

Файл перечитывается на каждом цикле обновления — перезапуск не нужен.
Если `apiKey` пустой, берётся переменная окружения `OPENROUTER_API_KEY`.

## Сборка

```bash
./build.sh        # -> dist/OpenRouter Widget.app
./make-icon.sh    # пересобрать иконку из Assets/icon-raw.jpg
```

Иконка сгенерирована Gemini Nano Banana и обработана скриптом
`Tools/make-icon.swift` (кроп, скругление, `.icns`).

## Удаление

```bash
launchctl bootout gui/$(id -u)/com.openrw.widget
rm -rf ~/Applications/"OpenRouter Widget.app" \
       ~/Library/LaunchAgents/com.openrw.widget.plist \
       ~/Library/"Application Support"/OpenRWWidget
```

## Лицензия

MIT
