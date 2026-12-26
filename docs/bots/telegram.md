# Бот Telegram

[`telegram_link.py`](../../python_backend/telegram_link.py) получает обновления через `getUpdates`. [`bot_keyboard.py`](../../python_backend/bot_keyboard.py) формирует меню «Timora в чате». [`schedule_digest.py`](../../python_backend/schedule_digest.py) отправляет расписание подписавшимся пользователям.

1. Создайте своего бота в BotFather. Сохраните его токен как `TELEGRAM_BOT_TOKEN` на сервере.
2. Задайте `TELEGRAM_MINIAPP_URL=https://ваш-домен/app/`. При необходимости укажите свои `TELEGRAM_CHANNEL_URL` и `TELEGRAM_CHANNEL` для привязки и проверки подписки.
3. Запустите один экземпляр обработчика на токен. Для выбранного здесь long polling у бота должен быть отключён прежний webhook.
4. Отправьте своему боту `/start`. Проверьте запуск мини-приложения и расписание через «Timora в чате».

[Развёртывание Timora](../SELF_HOSTING.md) · [Telegram Bot API](https://core.telegram.org/bots/api) · [Telegram Mini Apps](https://core.telegram.org/bots/webapps)
