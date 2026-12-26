# Timora

Timora объединяет расписания вузов, оценки и учебные материалы. Один сервер обслуживает приложения для iPhone, iPad и Android, мини-приложение и ботов Telegram и ВКонтакте.

## Где читать код

| Компонент | Путеводитель | С чего начать в коде |
| --- | --- | --- |
| iPhone и iPad | [Сборка iOS](iOS/UniqIOS/README.md) | [Навигация](iOS/UniqIOS/Sources/App/RootView.swift) · [Виджеты](iOS/UniqIOS/Widget/) |
| Android | [Сборка Android](android_app/native/README.md) | [Приложение](android_app/native/app/src/main/kotlin/com/timora/nativeapp/ui/TimoraApp.kt) · [Сеть](android_app/native/app/src/main/kotlin/com/timora/nativeapp/data/) |
| Мини-приложение Telegram и ВК | [Устройство мини-приложения](python_backend/miniapp/README.md) | [Клиент](python_backend/miniapp/app.js) · [Серверные маршруты](python_backend/mini_app.py) |
| Бот Telegram | [Настройка Telegram](docs/bots/telegram.md) | [Получение событий](python_backend/telegram_link.py) · [Меню](python_backend/bot_keyboard.py) |
| Бот ВКонтакте | [Настройка ВК](docs/bots/vk.md) | [Получение событий](python_backend/vk_link.py) · [Меню](python_backend/bot_keyboard.py) |
| Сервер | [Службы и тесты](python_backend/README.md) | [FastAPI](python_backend/native_api.py) · [Рассылки](python_backend/schedule_digest.py) |

## Руководства

- [Развернуть Timora на своём сервере](docs/SELF_HOSTING.md)
- [Подключить вуз и разобраться в работе парсеров](docs/PARSERS.md)
- [Работать с API и понимать ответы об ошибках](docs/API.md)
- [Оценка безопасности по OWASP](docs/security/README.md) и [канал сообщения об уязвимости](SECURITY.md)
- [Лицензирование и уведомления об авторстве](LICENSE.md)

PHP, архивы старых версий и внутренние материалы из рабочего репозитория в эту копию не входят. Для запуска используется Python-сервер в `python_backend/`. Релизы мобильных клиентов собираются отдельно.
