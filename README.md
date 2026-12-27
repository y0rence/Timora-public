<p align="center">
  <img src="python_backend/miniapp/timora-install-icon.png" width="84" height="84" alt="Логотип Timora">
</p>
<h1 align="center">Timora</h1>
<p align="center">Расписание вузов, оценки и учебные материалы для iPhone, iPad, Android, Telegram и ВКонтакте.</p>
<p align="center">
  <a href="https://y0rence.github.io/Timora-public/">Интерактивный обзор</a> ·
  <a href="docs/ARCHITECTURE.md">Архитектура</a> ·
  <a href="https://apps.apple.com/ru/app/timora-table/id6809709036">App Store</a> ·
  <a href="#код-по-компонентам">Исходники</a> ·
  <a href="docs/SELF_HOSTING.md">Развернуть Timora</a>
</p>

## Как устроена Timora

Приложения и мини-приложение обращаются к FastAPI. Боты используют общую логику расписания. Импортёры отдельно собирают и проверяют данные вузов, а сервер читает снимки расписаний и хранит пользовательское состояние в SQLite.

**[Схема компонентов и потоки данных](docs/ARCHITECTURE.md)** · **[Интерактивная архитектура](https://y0rence.github.io/Timora-public/#architecture)**

## Timora в App Store

<table>
  <tr>
    <th align="center">Главная</th>
    <th align="center">Расписание</th>
    <th align="center">Учёба</th>
  </tr>
  <tr>
    <td align="center"><a href="docs/showcase/images/app-store/iphone-home.webp"><img src="docs/showcase/images/app-store/iphone-home.webp" width="190" alt="Главная iPhone в галерее App Store"></a></td>
    <td align="center"><a href="docs/showcase/images/app-store/iphone-schedule.webp"><img src="docs/showcase/images/app-store/iphone-schedule.webp" width="190" alt="Расписание iPhone в галерее App Store"></a></td>
    <td align="center"><a href="docs/showcase/images/app-store/iphone-study.webp"><img src="docs/showcase/images/app-store/iphone-study.webp" width="190" alt="Учебные разделы Timora в галерее App Store"></a></td>
  </tr>
</table>

<details>
<summary>Экраны iPad и Android</summary>
<br>
<p align="center">
  <a href="docs/showcase/images/app-store/ipad-home.webp"><img src="docs/showcase/images/app-store/ipad-home.webp" width="300" alt="Двухколоночная главная iPad в галерее App Store"></a>
  &nbsp;
  <a href="docs/showcase/images/android-schedule.png"><img src="docs/showcase/images/android-schedule.png" width="180" alt="Расписание Timora на Android"></a>
</p>
</details>

В российском App Store на 27 декабря 2026 года доступна **6.6.3**. Сборка **6.6.6 (202612261701)** отправлена в TestFlight. [Что изменилось в магазине, бете и на сервере](docs/RELEASES.md).

В [интерактивном обзоре](https://y0rence.github.io/Timora-public/) есть галерея, фильтр обновлений и переключение между сценариями архитектуры. Для просмотра офлайн откройте [README.html](README.html) в браузере из скачанной копии репозитория.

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

- [Развёртывание Timora с нуля](docs/SELF_HOSTING.md) · Ubuntu, HTTPS, боты, импорт расписания, обновление и откат
- [История версий](docs/RELEASES.md) · App Store, TestFlight и сервер
- [Источники расписаний и добавление вуза](docs/PARSERS.md)
- [API, авторизация и ответы об ошибках](docs/API.md)
- [Оценка безопасности по OWASP](docs/security/README.md) и [сообщение об уязвимости](SECURITY.md)
- [Лицензирование и уведомления об авторстве](LICENSE.md)
