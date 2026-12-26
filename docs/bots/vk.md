# Бот и мини-приложение ВКонтакте

[`vk_link.py`](../../python_backend/vk_link.py) получает сообщения сообщества через Bots Long Poll. Меню берётся из [`bot_keyboard.py`](../../python_backend/bot_keyboard.py). Мини-приложение использует [общий веб-клиент](../../python_backend/miniapp/README.md).

1. В своём сообществе включите сообщения и Bots Long Poll с событиями для сообщений и нажатий кнопок. Задайте `VK_GROUP_ID` и `VK_GROUP_TOKEN` на сервере.
2. Для мини-приложения создайте приложение с HTTPS-адресом `/app/`. Задайте `VK_APP_ID`, `VK_APP_SECRET` и `VK_MINIAPP_URL`. `VK_SERVICE_KEY` и `VK_CLIENT_SECRET` подключайте только для сценариев, которые их используют.
3. Запустите сервер. Проверьте меню в личном чате с сообществом и запуск приложения из ВК. На проверку расписания из чата используйте тестового пользователя.

[Развёртывание Timora](../SELF_HOSTING.md) · [Документация VK](https://dev.vk.com/ru/api/bots-long-poll/getting-started)
