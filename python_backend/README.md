<p align="center"><a href="../README.md"><img src="../python_backend/miniapp/timora-install-icon.png" width="60" height="60" alt="Timora"></a></p>
<h1 align="center">Сервер Timora</h1>
<p align="center">FastAPI, расписания вузов, мини-приложение и боты.</p>
<p align="center"><a href="../README.md">Все компоненты</a> · <a href="../docs/README.md">Документация</a> · <a href="../docs/ARCHITECTURE.md">Архитектура</a> · <a href="../docs/SELF_HOSTING.md">Развёртывание</a> · <a href="../docs/API.md">API</a></p>

## Код и запуск

[FastAPI](native_api.py) обслуживает мобильные клиенты и монтирует [мини-приложение](miniapp/README.md) на `/app/`. Данные хранятся в SQLite. При запуске сервер включает фоновые задачи и ботов, для которых настроены токены.

| Задача | Код |
| --- | --- |
| Профили и сессии | [users.py](users.py) · [profile_sync.py](profile_sync.py) · [sessions.py](sessions.py) |
| Расписание и снимки | [html_sync.py](html_sync.py) · [provider_support.py](provider_support.py) · [путеводитель по парсерам](../docs/PARSERS.md) |
| Боты | [Telegram](telegram_link.py) · [VK](vk_link.py) · [общее меню](bot_keyboard.py) |
| Мини-приложение | [API мини-приложения](mini_app.py) · [статические файлы](miniapp/) |

[Установка и конфигурация](../docs/SELF_HOSTING.md) · [API](../docs/API.md)

После установки зависимостей из `requirements.txt` запустите проверки расписания из этого каталога.

```sh
PYTHONPATH=tests:. python -m unittest test_istu_provider test_usue_provider test_sibsutis_facts
```
