<p align="center">
  <img src="python_backend/miniapp/timora-install-icon.png" width="84" height="84" alt="Логотип Timora">
</p>
<h1 align="center">Timora</h1>
<p align="center">Расписание вузов, оценки и учебные материалы для iPhone, iPad, Android, Telegram и ВКонтакте.</p>
<p align="center">
  <a href="#экраны-приложений">Экраны</a> ·
  <a href="#код-по-компонентам">Исходники</a> ·
  <a href="docs/SELF_HOSTING.md">Развернуть Timora</a> ·
  <a href="https://mytimora.ru">Сайт проекта</a>
</p>

## Экраны приложений

<table>
  <tr>
    <th align="center">Главная · iPhone</th>
    <th align="center">Расписание · iPhone</th>
    <th align="center">Расписание · Android</th>
  </tr>
  <tr>
    <td align="center"><a href="docs/showcase/images/iphone-home.png"><img src="docs/showcase/images/iphone-home.png" width="190" alt="Главная iPhone с текущей парой и занятиями на сегодня"></a></td>
    <td align="center"><a href="docs/showcase/images/iphone-schedule.png"><img src="docs/showcase/images/iphone-schedule.png" width="190" alt="Расписание iPhone с тёмной темой"></a></td>
    <td align="center"><a href="docs/showcase/images/android-schedule.png"><img src="docs/showcase/images/android-schedule.png" width="187" alt="Дни недели и пары на экране Android"></a></td>
  </tr>
</table>

<details>
<summary>Учёба на iPhone и главная на iPad</summary>
<br>
<p align="center">
  <a href="docs/showcase/images/iphone-study.png"><img src="docs/showcase/images/iphone-study.png" width="174" alt="Средний балл, учебные таблицы и дедлайны на iPhone"></a>
  &nbsp;
  <a href="docs/showcase/images/ipad-home.png"><img src="docs/showcase/images/ipad-home.png" width="285" alt="Главная iPad с расписанием и сессией в двух колонках"></a>
</p>
</details>

[HTML-обзор](docs/showcase/index.html) с [CSS](docs/showcase/showcase.css) можно открыть в браузере из скачанной копии репозитория.

## Код по компонентам

| Компонент | Путеводитель | С чего начать в коде |
| --- | --- | --- |
| iPhone и iPad | [Сборка iOS](iOS/UniqIOS/README.md) | [Навигация](iOS/UniqIOS/Sources/App/RootView.swift) · [Виджеты](iOS/UniqIOS/Widget/) |
| Android | [Сборка Android](android_app/native/README.md) | [Приложение](android_app/native/app/src/main/kotlin/com/timora/nativeapp/ui/TimoraApp.kt) · [Сеть](android_app/native/app/src/main/kotlin/com/timora/nativeapp/data/) |
| Мини-приложение Telegram и ВК | [Устройство мини-приложения](python_backend/miniapp/README.md) | [Клиент](python_backend/miniapp/app.js) · [Серверные маршруты](python_backend/mini_app.py) |
| Бот Telegram | [Настройка Telegram](docs/bots/telegram.md) | [Получение событий](python_backend/telegram_link.py) · [Меню](python_backend/bot_keyboard.py) |
| Бот ВКонтакте | [Настройка ВК](docs/bots/vk.md) | [Получение событий](python_backend/vk_link.py) · [Меню](python_backend/bot_keyboard.py) |
| Сервер | [Службы и тесты](python_backend/README.md) | [FastAPI](python_backend/native_api.py) · [Рассылки](python_backend/schedule_digest.py) |

## Руководства

- [Развёртывание Timora на своём сервере](docs/SELF_HOSTING.md)
- [Источники расписаний и добавление вуза](docs/PARSERS.md)
- [API, авторизация и ответы об ошибках](docs/API.md)
- [Оценка безопасности по OWASP](docs/security/README.md) и [сообщение об уязвимости](SECURITY.md)
- [Лицензирование и уведомления об авторстве](LICENSE.md)
