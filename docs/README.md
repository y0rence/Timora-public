# Документация Timora Table

[README проекта](../README.md) · [Поиск по ключевым файлам](https://y0rence.github.io/Timora-public/#code) · [Интерактивная архитектура](https://y0rence.github.io/Timora-public/#architecture)

## Начать работу

| Задача | Куда перейти |
| --- | --- |
| Запустить Timora локально | [FastAPI и мини-приложение с новой SQLite-базой](SELF_HOSTING.md#10-локальная-проверка-перед-развёртыванием) |
| Развернуть Timora на сервере | [Ubuntu, HTTPS, импорт, боты и резервное копирование](SELF_HOSTING.md) · [Примеры конфигурации](../deploy/self-host/) |
| Разобраться в архитектуре | [Компоненты, маршруты и хранение данных](ARCHITECTURE.md) · [Контракт API](API.md) |
| Подключить вуз | [Как работают парсеры](PARSERS.md) · [Инструкция для провайдеров](../python_backend/ADD_INSTITUTION.md) |
| Узнать, что изменилось | [App Store, TestFlight и сервер](RELEASES.md) |

## Где искать код

| Компонент | Руководство | Точка входа |
| --- | --- | --- |
| iPhone и iPad | [Сборка iOS](../iOS/UniqIOS/README.md) | [Навигация](../iOS/UniqIOS/Sources/App/RootView.swift) · [Виджеты](../iOS/UniqIOS/Widget/) |
| Android | [Сборка Android](../android_app/native/README.md) | [Compose](../android_app/native/app/src/main/kotlin/com/timora/nativeapp/ui/TimoraApp.kt) · [Расписание](../android_app/native/app/src/main/kotlin/com/timora/nativeapp/data/ScheduleRepository.kt) |
| Мини-приложение Telegram и ВК | [Запуск и тесты](../python_backend/miniapp/README.md) | [Клиент](../python_backend/miniapp/app.js) · [Серверные маршруты](../python_backend/mini_app.py) |
| Боты | [Telegram](bots/telegram.md) · [ВКонтакте](bots/vk.md) | [Меню](../python_backend/bot_keyboard.py) · [Дайджест](../python_backend/schedule_digest.py) |
| Сервер | [Службы и тесты](../python_backend/README.md) | [FastAPI](../python_backend/native_api.py) · [Импорт расписания](../python_backend/html_sync.py) |

## Участие и условия использования

- [Подготовить pull request](../CONTRIBUTING.md) · [Правила общения](../CODE_OF_CONDUCT.md) · [Создать заявку](https://github.com/y0rence/Timora-public/issues/new/choose)
- [Сообщить об уязвимости](../SECURITY.md) · [Меры защиты](security/README.md)
- [Условия использования](../LICENSE.md) · [Сторонние компоненты](../NOTICE.md)
