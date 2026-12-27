<p align="center">
  <a href="https://y0rence.github.io/Timora-public/"><img src="docs/showcase/images/repository-cover.webp" width="900" alt="Timora Table. Главная в светлой теме и расписание в тёмной теме"></a>
</p>

# Timora Table

Расписание вузов, экзамены, оценки и учебники на iPhone, iPad, Android, в Telegram и ВКонтакте. В репозитории собраны клиенты, сервер, парсеры расписаний и инструкции для самостоятельного запуска.

[**Посмотреть приложение**](https://y0rence.github.io/Timora-public/) · [Архитектура](docs/ARCHITECTURE.md) · [Запустить Timora](docs/SELF_HOSTING.md) · [Участвовать](CONTRIBUTING.md)

[![Проверки GitHub Actions](https://github.com/y0rence/Timora-public/actions/workflows/checks.yml/badge.svg?branch=main)](https://github.com/y0rence/Timora-public/actions/workflows/checks.yml)

## Что умеет Timora

| Задача | Возможности |
| --- | --- |
| Расписание | Занятия по группе и преподавателю, ближайшие экзамены, виджеты и расписание в чатах Telegram и ВК. |
| Учёба | Оценки, средний балл, справки, PDF-учебники с сохранением страницы. Оценки и справки зависят от подключения ЭИОС вуза. |
| Работа с группой | Староста может публиковать групповые учебники и добавлять занятия. |

<details>
<summary><strong>Скриншоты iPhone, iPad и Android</strong></summary>
<br>
<p align="center">
  <a href="docs/showcase/images/app-store/iphone-home.webp"><img src="docs/showcase/images/app-store/iphone-home.webp" width="145" alt="Главная Timora для iPhone из App Store"></a>
  <a href="docs/showcase/images/app-store/ipad-home.webp"><img src="docs/showcase/images/app-store/ipad-home.webp" width="235" alt="Двухколоночная Timora для iPad из App Store"></a>
  <a href="docs/showcase/images/android-schedule.png"><img src="docs/showcase/images/android-schedule.png" width="143" alt="Расписание Timora на Android"></a>
</p>
</details>

[App Store](https://apps.apple.com/ru/app/timora-table/id6809709036) · [Версии App Store и TestFlight](docs/RELEASES.md) · [Галерея](https://y0rence.github.io/Timora-public/#store)

## Начать работу

| Цель | Инструкция |
| --- | --- |
| Проверить сервер и мини-приложение на своём компьютере | [Локальный запуск с новой SQLite-базой](docs/SELF_HOSTING.md#10-локальная-проверка-перед-развёртыванием) |
| Установить Timora на сервер | [Ubuntu, HTTPS, импорт, боты и резервное копирование](docs/SELF_HOSTING.md) |
| Подключить свой вуз | [Инструкция для провайдеров расписания](python_backend/ADD_INSTITUTION.md) |
| Посмотреть HTML-обзор офлайн | Откройте [README.html](README.html) в браузере из скачанной копии репозитория. |

Исходники можно получить по HTTPS. Для локального запуска сервера нужен Python 3.14.

```sh
git clone https://github.com/y0rence/Timora-public.git
cd Timora-public
```

## Как устроена Timora

iOS, Android и мини-приложение обращаются к FastAPI. Боты используют общую логику расписания. Импортёры отдельно собирают данные вузов и проверяют их перед заменой снимка. Сервер читает снимки и хранит пользовательское состояние в SQLite.

[Схема компонентов и потоки данных](docs/ARCHITECTURE.md) · [Интерактивная архитектура](https://y0rence.github.io/Timora-public/#architecture) · [Документация API](docs/API.md) · [Парсеры расписаний](docs/PARSERS.md)

## Код по компонентам

| Компонент | Путеводитель | С чего начать в коде |
| --- | --- | --- |
| iPhone и iPad | [Сборка iOS](iOS/UniqIOS/README.md) | [Навигация](iOS/UniqIOS/Sources/App/RootView.swift) · [Виджеты](iOS/UniqIOS/Widget/) |
| Android | [Сборка Android](android_app/native/README.md) | [Приложение](android_app/native/app/src/main/kotlin/com/timora/nativeapp/ui/TimoraApp.kt) · [Сеть](android_app/native/app/src/main/kotlin/com/timora/nativeapp/data/) |
| Мини-приложение Telegram и ВК | [Устройство мини-приложения](python_backend/miniapp/README.md) | [Клиент](python_backend/miniapp/app.js) · [Серверные маршруты](python_backend/mini_app.py) |
| Бот Telegram | [Настройка Telegram](docs/bots/telegram.md) | [Получение событий](python_backend/telegram_link.py) · [Меню](python_backend/bot_keyboard.py) |
| Бот ВКонтакте | [Настройка ВК](docs/bots/vk.md) | [Получение событий](python_backend/vk_link.py) · [Меню](python_backend/bot_keyboard.py) |
| Сервер | [Службы и тесты](python_backend/README.md) | [FastAPI](python_backend/native_api.py) · [Рассылки](python_backend/schedule_digest.py) |

## Участие в проекте

Для обычных ошибок, неточностей в расписании и предложений есть отдельные формы. Вопросы по аккаунту и отчёты об уязвимостях направляйте в личную поддержку.

[Создать заявку](https://github.com/y0rence/Timora-public/issues/new/choose) · [Подготовить pull request](CONTRIBUTING.md) · [Сообщить об уязвимости](SECURITY.md) · [Поддержка Timora](https://t.me/timora_support)

## Условия распространения

Для кода Timora опубликован проект условий распространения. У сторонних компонентов и ресурсов действуют собственные лицензии.

[Условия распространения Timora](LICENSE.md) · [Уведомления о сторонних компонентах](NOTICE.md)
