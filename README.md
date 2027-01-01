<p align="center">
  <img src="python_backend/miniapp/timora-install-icon.png" width="64" height="64" alt="Логотип Timora Table">
</p>

<h1 align="center">Timora Table</h1>

<p align="center">Независимый студенческий проект · расписание, экзамены, оценки и учебники</p>
<p align="center">
  <a href="https://y0rence.github.io/Timora-public/"><strong>Интерактивный обзор</strong></a> ·
  <a href="https://mytimora.ru/app/table/">Войти через браузер</a> ·
  <a href="docs/README.md">Документация</a> ·
  <a href="docs/SELF_HOSTING.md">Свой сервер</a>
</p>

<p align="center">
  <a href="https://github.com/y0rence/Timora-public/actions/workflows/checks.yml"><img src="https://github.com/y0rence/Timora-public/actions/workflows/checks.yml/badge.svg?branch=main" alt="Статус тестов main"></a><br>
  <a href="SECURITY.md">Безопасность</a> ·
  <a href="https://mytimora.ru/security/#tls">Сертификаты и подпись APK</a> ·
  <a href="LICENSE.md">Права на материалы</a> ·
  <a href="NOTICE.md">Лицензии компонентов</a>
</p>

<p align="center">
  <a href="docs/showcase/images/iphone-schedule.png"><img src="docs/showcase/images/iphone-schedule.png" width="22.08%" alt="Недельное расписание на iPhone в тёмной теме"></a>&nbsp;
  <a href="docs/showcase/images/ipad-home.png"><img src="docs/showcase/images/ipad-home.png" width="36%" alt="Двухколоночная главная Timora на iPad"></a>&nbsp;
  <a href="docs/showcase/images/android-schedule.png"><img src="docs/showcase/images/android-schedule.png" width="21.6%" alt="Расписание занятий и аудитории на Android"></a>
</p>
<p align="center">
  iPhone · iPad · Android<br>
  <a href="https://y0rence.github.io/Timora-public/#store">Все скриншоты</a> ·
  <a href="docs/RELEASES.md">История версий</a>
</p>

> **Ищете файл?** Откройте каталог и введите имя файла, часть пути или название компонента. [Поиск по ключевым файлам](https://y0rence.github.io/Timora-public/#code) · [Указатель документации](docs/README.md)

## Что умеет Timora

- **Расписание.** Пары по группе и преподавателю, ближайшие экзамены, виджеты и расписание в чатах Telegram и ВКонтакте.
- **Учёба.** Оценки, средний балл, справки и PDF-учебники с сохранением страницы. Оценки и справки доступны через подключённый ЭИОС вуза.
- **Группа.** Староста может добавлять занятия и делиться учебниками с группой.

## Начать работу

```sh
git clone https://github.com/y0rence/Timora-public.git
cd Timora-public
```

- **На компьютере.** Запустите FastAPI и мини-приложение с новой SQLite-базой. Нужен Python 3.14. [Локальный запуск](docs/SELF_HOSTING.md#10-локальная-проверка-перед-развёртыванием)
- **На своём сервере.** Настройте Ubuntu, HTTPS, импорт расписания, ботов и резервное копирование. [Развёртывание](docs/SELF_HOSTING.md)
- **Для своего вуза.** Посмотрите, как подключить источник расписания и проверить его ответы. [Добавление вуза](python_backend/ADD_INSTITUTION.md)

## Как устроена Timora

iOS, Android и мини-приложение обращаются к FastAPI. Боты используют общую логику расписания. Импортёры отдельно собирают данные вузов и проверяют их перед заменой снимка. Сервер читает снимки и хранит пользовательское состояние в SQLite.

[Схема компонентов](docs/ARCHITECTURE.md) · [Интерактивная архитектура](https://y0rence.github.io/Timora-public/#architecture) · [Документация API](docs/API.md) · [Парсеры](docs/PARSERS.md)

Для просмотра обзора офлайн откройте [README.html](README.html) в браузере из скачанной копии репозитория.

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

[![Проверки GitHub Actions](https://github.com/y0rence/Timora-public/actions/workflows/checks.yml/badge.svg?branch=main)](https://github.com/y0rence/Timora-public/actions/workflows/checks.yml)

Для обычных ошибок, неточностей в расписании и предложений есть отдельные формы. Вопросы по аккаунту и отчёты об уязвимостях направляйте в личную поддержку.

[Создать заявку](https://github.com/y0rence/Timora-public/issues/new/choose) · [Подготовить pull request](CONTRIBUTING.md) · [Правила общения](CODE_OF_CONDUCT.md) · [Сообщить об уязвимости](SECURITY.md) · [Поддержка Timora](https://t.me/timora_support)

## Условия использования

Для собственного кода и документации Timora Apache-2.0 рассматривается для будущего лицензирования. Сторонние компоненты и ресурсы распространяются по своим лицензиям.

[Условия использования материалов репозитория](LICENSE.md) · [Уведомления о сторонних компонентах](NOTICE.md)
