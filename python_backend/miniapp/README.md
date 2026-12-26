# Мини-приложение Timora

Один веб-клиент для Telegram и ВК. [Разметка](index.html), [загрузка](boot.js), [логика экранов](app.js), [выбор API](apiroute.js). FastAPI раздаёт клиент по `/app/`, а запросы к профилю, расписанию и учебным данным принимает [`mini_app.py`](../mini_app.py) по `/api/mini/`.

Клиент передаёт серверу данные запуска платформы. Сервер проверяет их до доступа к профилю. Храните ключи ботов и VK Mini Apps в окружении сервера. Для входа используйте URL запуска из кабинета соответствующей платформы с HTTPS.

```sh
node --test apiroute.test.js lessons.test.js eios-errors.test.js grade-average.test.js
```

[Развёртывание](../../docs/SELF_HOSTING.md) · [Telegram](../../docs/bots/telegram.md) · [ВКонтакте](../../docs/bots/vk.md)
