# Установка Timora на своём сервере

Для одного экземпляра достаточно Linux, Python 3.14, Git, SQLite и обратного прокси с HTTPS. Для теста подойдёт компьютер и локальный порт `8090`. Для доступа из Telegram или ВК нужен внешний HTTPS-домен и свои учётные записи платформ. Параметры сервисов и данные рабочих пользователей Timora в репозитории отсутствуют.

## 1. Локальный запуск

```sh
cd python_backend
python3.14 -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements.txt
mkdir -p "$PWD/var"
export DB_PATH="$PWD/var/timora.sqlite3"
export TIMORA_SNAPSHOT_DIR="$PWD/var"
export REQUIRE_SESSION_TOKEN=1
export USER_DATA_KEY="$(python -c 'import base64,secrets; print(base64.urlsafe_b64encode(secrets.token_bytes(32)).decode())')"
uvicorn native_api:app --host 127.0.0.1 --port 8090
```

В другом окне проверьте готовность API и раздачу мини-приложения.

```sh
curl -fsS http://127.0.0.1:8090/health
curl -fsS http://127.0.0.1:8090/health/ready
curl -fsS -o /dev/null http://127.0.0.1:8090/app/
```

Для постоянной установки один раз создайте `USER_DATA_KEY` и сохраните его вместе с инструкцией восстановления, отдельно от БД и Git. При следующем запуске с той же базой используйте тот же ключ.

## 2. Служба на Linux

Примеры рассчитаны на приложение в `/opt/timora/app/python_backend`, окружение Python в `/opt/timora/venv` и данные в `/var/lib/timora`. Адаптируйте пути в примерах, если структура на сервере отличается. Клонируйте этот репозиторий в `/opt/timora/app` из своей учётной записи с доступом к нему.

```sh
sudo useradd --system --home-dir /var/lib/timora --shell /usr/sbin/nologin timora
sudo install -d -o timora -g timora -m 750 /var/lib/timora
sudo install -d -m 750 /etc/timora
sudo python3.14 -m venv /opt/timora/venv
sudo /opt/timora/venv/bin/python -m pip install -r /opt/timora/app/python_backend/requirements.txt
sudo install -m 600 /opt/timora/app/deploy/self-host/timora.env.example /etc/timora/timora.env
sudoedit /etc/timora/timora.env
sudo install -m 644 /opt/timora/app/deploy/self-host/timora.service /etc/systemd/system/timora.service
sudo systemctl daemon-reload
sudo systemctl enable --now timora
sudo journalctl -u timora -n 40 --no-pager
curl -fsS http://127.0.0.1:8090/health/ready
```

В `timora.env` задайте `USER_DATA_KEY`, `DB_PATH`, `TIMORA_SNAPSHOT_DIR` и свои HTTPS-адреса. Для LTS-дистрибутива, в котором нет Python 3.14, установите поддерживаемый пакет Python или запустите в контейнере с тем же интерпретатором. Служба запускает один процесс, поскольку в нём работают боты и фоновые задачи. Порт Uvicorn остаётся на loopback.

## 3. HTTPS, мини-приложение и клиенты

Направьте DNS своего домена на сервер. Установите Caddy и добавьте блок из [Caddyfile.example](../deploy/self-host/Caddyfile.example), заменив `timora.example.org` на свой домен. Разрешите входящие подключения к 80 и 443, затем проверьте конфигурацию командой `sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile` и перезагрузите службу Caddy. Проверьте `/health`, `/health/ready` и `/app/` через HTTPS.

- Настройте [бота Telegram](bots/telegram.md) и [бота ВК](bots/vk.md) отдельно. Без токенов эти обработчики не запускаются.
- В [iOS](../iOS/UniqIOS/README.md) и [Android](../android_app/native/README.md) укажите свой API и идентификаторы приложения. Подпись, вход через Apple и VK, пуши APNs и ссылки вашего проекта настраиваются отдельно.
- Для публикации собственной версии задайте свои поддержку, страницы конфиденциальности и пользовательские условия. Примеры Timora описывают чужой для нового оператора сервис и требуют замены.
- Timora Mind, уведомления и источники университетов зависят от отдельных подключений. Используйте свои ключи и аккаунты, только при наличии доступа к соответствующему сервису.

## 4. Расписания и обслуживание

Для HTML-источников под пользователем `timora` выполните `html_sync.py <код_вуза> --dry-run`. После проверки отчёта запустите без `--dry-run`, чтобы записать снимок в `TIMORA_SNAPSHOT_DIR`. Частоту выбирайте по правилам источника. Сбор СибГУТИ требует настроенного официального доступа импортёра. [Схема парсеров и обновлений](PARSERS.md)

Для резервирования используйте SQLite backup API или штатную команду `.backup` из `sqlite3`. Ограничьте доступ к файлам снимков, базе, резервным копиям и окружению. Проверяйте восстановление на отдельном экземпляре. Контролируйте `/health/ready`, возраст снимков, ошибки синхронизации, объём диска и выпуск обновлений зависимостей.
