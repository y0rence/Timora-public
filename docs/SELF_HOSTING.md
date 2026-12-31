# Развёртывание Timora на своём сервере

Основной маршрут рассчитан на **Ubuntu 26.04 LTS**, доступ по SSH, один экземпляр Timora, Python 3.14, SQLite и Caddy. Начните с проверки API и мини-приложения. Ботов и синхронизацию расписаний подключайте по отдельности, чтобы видеть, на каком этапе возникла ошибка.

1. [Подготовить сервер и домен](#1-подготовьте-сервер-и-домен)
2. [Загрузить исходники и установить зависимости](#2-загрузите-исходники-и-установите-зависимости)
3. [Настроить окружение и ключ данных](#3-настройте-окружение-и-ключ-данных)
4. [Запустить API как службу](#4-запустите-api-как-службу)
5. [Настроить HTTPS в Caddy](#5-настройте-https-в-caddy)
6. [Импортировать расписание](#6-импортируйте-расписание)
7. [Подключить Telegram и ВК](#7-подключите-telegram-и-вк)
8. [Подключить мобильные клиенты и дополнительные функции](#8-подключите-мобильные-клиенты-и-дополнительные-функции)
9. [Резервирование, обновление и диагностика](#9-резервирование-обновление-и-диагностика)
10. [Локальная проверка перед развёртыванием](#10-локальная-проверка-перед-развёртыванием)

## 1. Подготовьте сервер и домен

Для одного учебного экземпляра начните с 2 виртуальных ядер, 2 ГБ оперативной памяти и 10 ГБ свободного места. Размер базы, вложений и резервных копий зависит от числа пользователей и вузов. Для публичного HTTPS укажите в DNS запись `A` на IPv4 сервера. Добавляйте `AAAA`, если сервер принимает входящие подключения по IPv6. В сетевом экране оставьте действующий SSH и разрешите входящий TCP на `80` и `443`. Порт `8090` используется только между Caddy и Python на одном сервере.

`timora.example.org` ниже — пример. Замените его своим доменом. Команды установки рассчитаны на новый каталог `/opt/timora`. Если Timora уже работает, сначала сделайте резервную копию и используйте раздел обновления.

```bash
sudo apt update
sudo apt install -y git curl ca-certificates sqlite3 dnsutils python3.14 python3.14-venv
python3.14 --version
dig +short A timora.example.org
dig +short AAAA timora.example.org
```

[Python 3.14 в Ubuntu 26.04](https://packages.ubuntu.com/resolute/python3.14) · [Автоматический HTTPS в Caddy](https://caddyserver.com/docs/automatic-https)

## 2. Загрузите исходники и установите зависимости

Выполняйте команды из своей обычной учётной записи администратора. Публичный репозиторий можно клонировать по HTTPS без входа в GitHub. При развёртывании форка подставьте его адрес.

```bash
sudo useradd --system --user-group --home-dir /var/lib/timora --shell /usr/sbin/nologin timora
sudo install -d -m 0755 /opt/timora
sudo install -d -m 0755 -o "$(id -un)" -g "$(id -gn)" /opt/timora/app
sudo install -d -m 0750 -o timora -g timora /var/lib/timora
sudo install -d -m 0750 /etc/timora

git clone https://github.com/y0rence/Timora-public.git /opt/timora/app
git -C /opt/timora/app rev-parse --short HEAD
sudo python3.14 -m venv /opt/timora/venv
sudo /opt/timora/venv/bin/python -m pip install -r /opt/timora/app/python_backend/requirements.txt
/opt/timora/venv/bin/python -m pip check
```

Служба читает код из `app/python_backend`, а запись ведёт в `/var/lib/timora`. Обновления исходников выполняет администратор. На сервере с уже существующим пользователем `timora` проверьте его параметры командой `id timora` и используйте ту же учётную запись.

## 3. Настройте окружение и ключ данных

Скопируйте пример и укажите свой домен. Установка создаёт файл только при его отсутствии. Для действующего экземпляра правьте существующий файл через `sudoedit`.

```bash
if ! sudo test -e /etc/timora/timora.env; then
  sudo install -m 0600 /opt/timora/app/deploy/self-host/timora.env.example /etc/timora/timora.env
fi
sudoedit /etc/timora/timora.env
```

| Переменная | Что указать |
| --- | --- |
| `DB_PATH` | `/var/lib/timora/timora.sqlite3` — путь к основной базе |
| `TIMORA_SNAPSHOT_DIR` | `/var/lib/timora` — где лежат снимки расписаний |
| `REQUIRE_SESSION_TOKEN` | `1` для нативных клиентов с сессиями устройства |
| `USER_DATA_KEY` | Сгенерированный ключ в URL-safe Base64. Один ключ на весь срок жизни этой базы |
| `TIMORA_ENDPOINTS` | `https://timora.example.org` — допустимый HTTPS-адрес вашего API |
| `DEFAULT_STUDENT_GROUP` | Оставьте пустым до выбора вуза и группы для фонового прогрева |
| `TELEGRAM_*`, `VK_*` | Заполните только после настройки собственных ботов и мини-приложений |

Сгенерируйте ключ **один раз для новой базы**. Команда ниже читает и изменяет файл окружения от имени `root`, подставляет ключ вместо пустого `USER_DATA_KEY=` и прекращает работу, если поле уже заполнено. Сам ключ в вывод не попадает.

```bash
sudo /opt/timora/venv/bin/python - <<'PY'
import base64
import secrets
from pathlib import Path

path = Path('/etc/timora/timora.env')
lines = path.read_text().splitlines()
slots = [i for i, line in enumerate(lines) if line.startswith('USER_DATA_KEY=')]
if len(slots) != 1 or lines[slots[0]] != 'USER_DATA_KEY=':
    raise SystemExit('Ожидалось одно пустое поле USER_DATA_KEY=')
key = base64.urlsafe_b64encode(secrets.token_bytes(32)).decode()
lines[slots[0]] = f'USER_DATA_KEY={key}'
path.write_text('\n'.join(lines) + '\n')
print('Ключ сохранён в файле окружения')
PY
sudo stat -c '%a %U %n' /etc/timora/timora.env
```

Для сохранения доступа к шифрованным полям после восстановления базы нужен исходный `USER_DATA_KEY`. Храните зашифрованную резервную копию ключа отдельно от базы. В `timora.env` оставьте `TG_API_KEY` и `INTERNAL_SECRET` пустыми, если у вас нет собственного старого шлюза для этих интеграций.

## 4. Запустите API как службу

```bash
sudo install -m 0644 /opt/timora/app/deploy/self-host/timora.service /etc/systemd/system/timora.service
sudo systemctl daemon-reload
sudo systemctl enable --now timora
sudo systemctl status timora --no-pager
curl -fsS http://127.0.0.1:8090/health
curl -fsS http://127.0.0.1:8090/health/ready
curl -fsS -o /dev/null -w 'Мини-приложение: %{http_code}\n' http://127.0.0.1:8090/app/
```

`/health` подтверждает, что сервер отвечает. `/health/ready` проверяет доступ к SQLite и свободное место. `/app/` должен вернуть `200`. Чтобы увидеть ошибку запуска, проверьте журнал:

```bash
sudo journalctl -u timora -n 80 --no-pager
sudo ss -ltnp | grep ':8090'
```

Используйте один процесс Uvicorn на экземпляр. В его старте запускаются фоновые задачи и получение обновлений ботов, поэтому несколько процессов могут выполнять одну и ту же работу параллельно.

## 5. Настройте HTTPS в Caddy

Установите Caddy по инструкции для вашего дистрибутива. На новом сервере можно использовать [пример Caddyfile](../deploy/self-host/Caddyfile.example). Если на хосте уже есть сайты, добавьте только блок для домена Timora в действующую конфигурацию.

```caddyfile
timora.example.org {
    encode zstd gzip
    reverse_proxy 127.0.0.1:8090
}
```

Проверьте конфигурацию и доступ снаружи.

```bash
sudo caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
sudo systemctl enable --now caddy
sudo systemctl reload caddy
curl -fsS https://timora.example.org/health
curl -fsS https://timora.example.org/health/ready
curl -fsS -o /dev/null -w 'Мини-приложение: %{http_code}\n' https://timora.example.org/app/
```

Проверьте, что сертификат продлевается автоматически. Если сертификат не выдан, сверяйте DNS, доступность портов и сообщения `sudo journalctl -u caddy -n 80 --no-pager`. Мини-приложение на собственном домене ходит в API того же домена. Опубликуйте свои контакты и документы о работе с данными до регистрации пользователей.

[Установка Caddy](https://caddyserver.com/docs/install) · [Обратный прокси](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy)

## 6. Импортируйте расписание

На свежем сервере список вузов доступен сразу, а расписание появляется после загрузки данных источника. Узнайте код вуза в [`institutions.py`](../python_backend/institutions.py). Например, `usue` — УрГЭУ, `istu` — ИРНИТУ. Пример ниже использует публичное расписание УрГЭУ. Начните с разрешённого источника и тестовой выборки. У каждого вуза свои правила доступа и частота публикации.

```bash
sudo -u timora env TIMORA_SNAPSHOT_DIR=/var/lib/timora \
  /opt/timora/venv/bin/python /opt/timora/app/python_backend/html_sync.py usue \
  --dry-run --only 'НАЗВАНИЕ_ГРУППЫ_С_САЙТА'
sudo -u timora ls -l /var/lib/timora/usue_sync_dry.json
```

В отчёте проверьте даты, число групп и ошибки источника. После проверки снимка запустите обычный сбор. Он обновляет снимок при успешной проверке полноты.

```bash
sudo -u timora env TIMORA_SNAPSHOT_DIR=/var/lib/timora \
  /opt/timora/venv/bin/python /opt/timora/app/python_backend/html_sync.py usue
sudo -u timora ls -l /var/lib/timora/usue_snapshot.json /var/lib/timora/usue_sync_last.json
```

Когда круг загрузки проходит вручную, добавьте отдельную `systemd`-задачу `Type=oneshot` с той же командой и таймер. Пример для отдельного вуза:

```ini
# /etc/systemd/system/timora-usue.service
[Unit]
Description=Снимок расписания УрГЭУ для Timora
After=network-online.target
[Service]
Type=oneshot
User=timora
Group=timora
Environment=TIMORA_SNAPSHOT_DIR=/var/lib/timora
ExecStart=/opt/timora/venv/bin/python /opt/timora/app/python_backend/html_sync.py usue
```

```ini
# /etc/systemd/system/timora-usue.timer
[Unit]
Description=Периодический импорт расписания УрГЭУ
[Timer]
OnCalendar=*-*-* 04:00:00 Asia/Yekaterinburg
Persistent=true
RandomizedDelaySec=300
[Install]
WantedBy=timers.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now timora-usue.timer
systemctl list-timers timora-usue.timer
sudo journalctl -u timora-usue.service -n 40 --no-pager
```

СибГУТИ использует [отдельный импортёр](../python_backend/sibsutis_sync.py) для плана, фактических изменений и экзаменов. Для запуска нужны разрешённый аккаунт импортёра, `EIOS_SYNC_LOGIN`, подключённые учётные данные этого аккаунта, сохранённые в БД Timora, и действующий доступ к источнику. Используйте тот же `DB_PATH` и ключ данных, что у API. Если доступ вуз ограничил, храните последний успешный снимок и при необходимости согласуйте доступ с вузом.

### Пересдачи СибГУТИ

График пересдач загружается отдельно от пар и экзаменов. Таймер проверяет список листов каждый день в 07:20 по Новосибирску. Если один из листов временно недоступен, API продолжает читать последний успешный снимок. По умолчанию снимок хранится рядом с `DB_PATH`. Для своего общедоступного источника задайте `RETAKES_DOC_ID` в `timora.env`.

```bash
sudo install -m 0644 /opt/timora/app/deploy/self-host/timora-retakes.service /etc/systemd/system/
sudo install -m 0644 /opt/timora/app/deploy/self-host/timora-retakes.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl start timora-retakes.service
sudo systemctl enable --now timora-retakes.timer
systemctl list-timers timora-retakes.timer
sudo journalctl -u timora-retakes.service -n 20 --no-pager
```

Если данные расположены отдельно от `/var/lib/timora`, укажите их каталог в `ReadWritePaths` службы. Для первого запуска создайте этот каталог с владельцем `timora`.

[Схема парсеров и обновлений](PARSERS.md)

## 7. Подключите Telegram и ВК

Настройте сначала один сервис, проверьте его, затем включайте второй.

| Сценарий | Что добавить в `timora.env` | Как проверить |
| --- | --- | --- |
| Бот Telegram | `TELEGRAM_BOT_TOKEN` своего бота, `TELEGRAM_MINIAPP_URL=https://timora.example.org/app/` | `/start` в личном чате с ботом. Кнопка мини-приложения открывает ваш домен |
| Бот ВК | `VK_GROUP_ID`, `VK_GROUP_TOKEN`. Включите сообщения и Bots Long Poll в своём сообществе | Сообщение боту из тестового аккаунта. Меню открывает расписание выбранной группы |
| Мини-приложение ВК | `VK_APP_ID`, `VK_APP_SECRET` и `VK_MINIAPP_URL`. В кабинете VK App укажите `https://timora.example.org/app/` | Запуск из ВК. Профиль и выбор группы сохраняются после перезапуска |

Для Telegram с этим сервером используйте long polling. Если токен уже обслуживает другая копия бота, перенесите его только после остановки старого процесса. Проверку сообщений и запуска мини-приложения проводите на своём тестовом боте.

```bash
sudoedit /etc/timora/timora.env
sudo systemctl restart timora
sudo journalctl -u timora -n 60 --no-pager
```

[Telegram](bots/telegram.md) · [ВКонтакте](bots/vk.md)

## 8. Подключите мобильные клиенты и дополнительные функции

- **iOS и iPadOS.** Для отладочного запуска задайте `SIBUTKI_NATIVE_API_BASE=https://timora.example.org` в окружении схемы Run. В своей дистрибуции обновите [адреса API](../iOS/UniqIOS/Sources/Core/Networking/TimoraEndpoints.swift) и проверьте [параметры подписи](../iOS/UniqIOS/README.md).
- **Android.** Для отладочного APK можно передать `-PtimoraApiBase=https://timora.example.org` в Gradle. Для независимого релиза укажите свои `API_BASE`, `API_FALLBACK` и остальные адреса в [`app/build.gradle.kts`](../android_app/native/app/build.gradle.kts). Выберите свои `applicationId` и ключ подписи. [Сборка Android](../android_app/native/README.md)
- **Пуши iOS.** Настройте APNs для собственного приложения. Сервер читает `APNS_KEY_PATH`, `APNS_KEY_ID`, `APNS_TEAM_ID` и `APNS_TOPIC`. Значение topic должно соответствовать bundle ID сборки. Файл ключа должен быть читаем только службой. Доставку проверяйте на реальном iPhone.
- **Timora Mind.** Подключите свои модели и ключи после проверки базового приложения. `AI_MODELS`, `AI_KEYS` и `AI_BASES` задаются позиционно. Значения ключей хранятся на сервере. Проверьте стоимость и доступные лимиты у своего поставщика.
- **Оценки, справки и ЭИОС.** Доступность зависит от интеграции конкретного вуза и доступа аккаунта. Проверьте вход, чтение и видимость данных на отдельном тестовом аккаунте.

Минимальный сценарий приёмки: открыть `/app/`, выбрать вуз и группу, сравнить неделю с источником, перезапустить приложение и проверить сохранение выбора. Для ботов добавьте проверку `/start`, вуза, группы и перехода к расписанию.

## 9. Резервирование, обновление и диагностика

**Резервная копия.** Для работающего SQLite используйте `.backup`, чтобы получить согласованный файл, в том числе при включённом WAL. Инструкция с `umask 077` сохраняет копию, доступную только `root`.

```bash
sudo install -d -m 0700 /var/backups/timora
sudo sh -c 'set -eu; umask 077; snapshot=/var/backups/timora/timora-$(date -u +%Y%m%dT%H%M%SZ).sqlite3; sqlite3 /var/lib/timora/timora.sqlite3 ".backup $snapshot"; sqlite3 "$snapshot" "PRAGMA quick_check;"'
```

Храните отдельно ключ данных, снимки источников и конфигурацию. Перед принятием резервной копии проверьте её на отдельном экземпляре с отключёнными ботами и без уведомлений. Для восстановления на сервере скопируйте проверенную базу в новый файл с владельцем `timora`, укажите его в `DB_PATH`, оставьте тот же `USER_DATA_KEY` и перезапустите службу. Исходная база останется доступной для анализа.

**Обновление.** Сохраните текущий SHA, сделайте резервную копию и проверьте новый коммит на отдельной установке. Во время планового обслуживания загрузите только проверенные изменения. Если изменились форматы БД, учитывайте это при откате к старому коду.

```bash
git -C /opt/timora/app status --short
git -C /opt/timora/app rev-parse HEAD
git -C /opt/timora/app fetch origin
sudo systemctl stop timora
git -C /opt/timora/app merge --ff-only origin/main
sudo /opt/timora/venv/bin/python -m pip install -r /opt/timora/app/python_backend/requirements.txt
sudo systemctl start timora
curl -fsS http://127.0.0.1:8090/health/ready
```

При откате остановите службу, переключите исходники на записанную ревизию, восстановите соответствующие зависимости и при необходимости используйте совместимую базу. Перед переключением базы оцените, какие данные появились после резервной копии.

| Симптом | Куда смотреть |
| --- | --- |
| Служба не стартует | `systemctl status timora`, `journalctl -u timora`, версия Python и пути среды |
| `/health` отвечает, `/health/ready` возвращает `503` | Права пользователя `timora` на каталог и SQLite, занятое место на диске |
| По HTTPS `502`, на `127.0.0.1:8090` запрос проходит | Конфигурация `reverse_proxy`, журнал Caddy и настройки локальной сети |
| Мини-приложение открывается, вход не проходит | Домен в кабинете платформы, соответствие токена приложению и запуск из самого мессенджера |
| У бота две копии или пропадают обновления | Активные процессы для токена и режим получения обновлений |
| Вуз есть, свежего расписания нет | Отчёт обхода, возраст снимка, группа и доступность источника. Пустой день и отсутствие данных проверяются отдельно |
| После восстановления недоступны личные данные | Совпадение базы и `USER_DATA_KEY` с резервной копией |

## 10. Локальная проверка перед развёртыванием

Команды используют временную базу, независимый ключ и loopback. Укажите Python 3.14 из вашей установки.

```bash
cd python_backend
python3.14 -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements.txt
runtime_dir=$(mktemp -d)
export DB_PATH="$runtime_dir/timora.sqlite3"
export TIMORA_SNAPSHOT_DIR="$runtime_dir"
export REQUIRE_SESSION_TOKEN=1
export DEFAULT_STUDENT_GROUP=
export USER_DATA_KEY="$(python -c 'import base64,secrets; print(base64.urlsafe_b64encode(secrets.token_bytes(32)).decode())')"
python -m uvicorn native_api:app --host 127.0.0.1 --port 8090
```

В другом окне проверьте `http://127.0.0.1:8090/health/ready` и `http://127.0.0.1:8090/app/`. Для теста сессии используйте новый тестовый идентификатор. Не публикуйте значения `Authorization` и токены из ответов в отчётах.

[API](API.md) · [Архитектура парсеров](PARSERS.md) · [Безопасность](security/README.md) · [Обзор Timora](../README.html)
