<p align="center"><a href="../../README.md"><img src="../../python_backend/miniapp/timora-install-icon.png" width="60" height="60" alt="Timora"></a></p>
<h1 align="center">Мини-приложение Timora</h1>
<p align="center">Один веб-клиент для Telegram и ВКонтакте.</p>
<p align="center"><a href="../../README.md">Все компоненты</a> · <a href="../../docs/README.md">Документация</a> · <a href="../../docs/SELF_HOSTING.md">Развёртывание</a> · <a href="../../docs/API.md">API</a></p>

## Код и запуск

Один веб-клиент для Telegram и ВК. [Разметка](index.html), [загрузка](boot.js), [логика экранов](app.js), [выбор API](apiroute.js). FastAPI раздаёт клиент по `/app/`, а запросы к профилю, расписанию и учебным данным принимает [`mini_app.py`](../mini_app.py) по `/api/mini/`.

Клиент передаёт серверу данные запуска платформы. Сервер проверяет их до доступа к профилю. Для проверки интерфейса откройте `/app/` после [локального запуска Timora](../../docs/SELF_HOSTING.md#10-локальная-проверка-перед-развёртыванием). Для проверки входа откройте мини-приложение из Telegram или ВК через настроенный HTTPS-адрес. Храните ключи платформ в окружении сервера.

Тесты запускаются из этого каталога с Node.js 22.

```sh
node --test apiroute.test.js lessons.test.js eios-errors.test.js grade-average.test.js
```

[Развёртывание](../../docs/SELF_HOSTING.md) · [Telegram](../../docs/bots/telegram.md) · [ВКонтакте](../../docs/bots/vk.md)
