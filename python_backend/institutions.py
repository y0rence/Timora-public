"""
Реестр поддерживаемых вузов (сеть институтов).

Архитектура масштабирования:
  • Каждый вуз — запись в INSTITUTIONS с конфигом (URL API/сайта, чётность, нужен ли прокси,
    какой провайдер обрабатывает, список фич, имена env-переменных с токенами).
  • Поле `logo` — путь к квадратному PNG в miniapp/logos/. Клиенты берут его из
    /api/institutions, поэтому логотип нового вуза не требует обновления приложения.
  • Поле `provider` указывает, какой код обслуживает вуз. Сейчас реализован один — "sibsutis"
    (см. native_api.py + eios_client.py).
  • Чтобы ДОБАВИТЬ ВУЗ:
      1) добавь сюда запись (по образцу sibsutis / закомментированного nstu);
      2) если у вуза другое API/ЭИОС — реализуй провайдер (модуль `providers/<id>.py`
         с функциями schedule/exams/teachers/grades/certificates) и подключи в native_api
         по `cfg["provider"]`. Если API совместимо с СибГУТИ — переиспользуй "sibsutis".
  • Клиент (iOS/бот) шлёт в запросах поле `institution` (по умолчанию "sibsutis").
    Эндпоинт `/api/institutions` отдаёт список доступных вузов для выбора в UI.
"""
from datetime import date, datetime, timezone
from zoneinfo import ZoneInfo

DEFAULT_INSTITUTION = "sibsutis"
# Пояс сервера (логи, таймеры обхода); у вузов свой пояс — в поле «tz» записи.
DEFAULT_TZ = "Asia/Novosibirsk"

# Полный набор возможностей (эталон — СибГУТИ). Чего нет у вуза, то показывается
# в приложении как «Скоро».
ALL_FEATURES = ["schedule", "exams", "teachers", "groups", "grades", "certificates"]

INSTITUTIONS = {
    "sibsutis": {
        "id": "sibsutis",
        "logo": "/app/logos/sibsutis.png",
        "name": "Сибирский государственный университет телекоммуникаций и информатики",
        "short": "СибГУТИ",
        "schedule_api": "https://sibsutis.ru/api/schedule",   # update_tokens / get_plan_schedule / get_exam_schedule
        "site_base": "https://sibsutis.ru",                    # /auth/ , /students/eios/otsenki/ , /students/certificate/
        "eios_url": "https://sibsutis.ru/students/eios/",      # кнопка «перейти в эиос» в чате с ботом
        "parity_base": "2026-08-31",                           # понедельник 1-й (нечётной) недели ОСЕННЕГО семестра (1 сент 2026 — вт)
        "teaching_end": "2026-12-31",                          # последний день занятий осеннего семестра; позже — сессия (только экзамены)
        "needs_proxy": True,                                   # API доступно только с резидентского RU-IP (через прокси)
        "provider": "sibsutis",
        "features": ["schedule", "exams", "teachers", "groups", "grades", "certificates", "private_grades"],
        "token_env": {"refresh": "SIBSUTIS_REFRESH_TOKEN", "access": "SIBSUTIS_ACCESS_TOKEN"},
    },
    # ── Колледжи (открытые HTML-расписания, без ЭИОС: оценки/справки = «Скоро») ──
    "nktt": {
        "id": "nktt",
        "name": "Новосибирский колледж транспортных технологий им. Н.А. Лунина",
        "short": "НКТТ",
        "site_base": "https://nktt.ru",
        "needs_proxy": False,
        "provider": "nktt",                 # providers_nktt.py — статичный HTML (table.waffle)
        "features": ["schedule", "groups"],  # без teachers/exams/grades/certificates
    },
    "ntgt": {  # НТЖТ — расписание в Excel-файле, парсер в работе
        "id": "ntgt",
        "name": "Новосибирский техникум железнодорожного транспорта",
        "short": "НТЖТ",
        "site_base": "https://www.ntgt.ru",
        "needs_proxy": False,
        "provider": "ntgt",
        "features": [],
    },
    "nkpiit": {  # НКПиИТ — онлайн-расписание (printcollege.ru), парсер в работе
        "id": "nkpiit",
        "name": "Новосибирский колледж печати и информационных технологий",
        "short": "НКПиИТ",
        "site_base": "https://printcollege.ru",
        "needs_proxy": False,
        "provider": "nkpiit",
        "features": [],
    },
    # ── Вузы с открытым HTML-расписанием (без ЭИОС: оценки/справки = «Скоро») ──
    "nstu": {
        "id": "nstu",
        "logo": "/app/logos/nstu.png",
        "name": "Новосибирский государственный технический университет",
        "short": "НГТУ",
        "site_base": "https://www.nstu.ru",
        "needs_proxy": False,                # открытое расписание НГТУ доступно напрямую
        "provider": "nstu",                  # providers_nstu.py — HTML страницы расписания
        "sync": 1,                         # полный обход (html_sync.py) раз в 1 сут.; сбой — в утреннем отчёте
        "features": ["schedule", "groups"],
    },
    "nsuada": {
        "id": "nsuada",
        "logo": "/app/logos/nsuada.png",
        "name": "Новосибирский государственный университет архитектуры, дизайна и искусств",
        "short": "НГУАДИ",
        "site_base": "https://nsuada.ru",
        "needs_proxy": True,
        "provider": "nsuada",                # providers_nsuada.py — POST-форма расписания
        "sync": 1,                         # полный обход (html_sync.py) дважды в сутки: 05:00 и 12:30 НСК (timer); сбой — в утреннем отчёте
        "features": ["schedule", "groups"],
    },
    "kemsu": {
        "id": "kemsu",
        "logo": "/app/logos/kemsu.png",
        "name": "Кемеровский государственный университет",
        "short": "КемГУ",
        "city": "Кемерово",
        "site_base": "https://kemsu.ru",
        "needs_proxy": True,                 # kemsu.ru открыт только с российских адресов
        "provider": "kemsu",                 # providers_kemsu.py — снимок PDF-расписаний на семестр
        "features": ["schedule", "groups"],
    },
    "kuzstu": {
        "id": "kuzstu",
        "logo": "/app/logos/kuzstu.png",
        "name": "Кузбасский государственный технический университет имени Т. Ф. Горбачёва",
        "short": "КузГТУ",
        "city": "Кемерово",
        "site_base": "https://kuzstu.ru",
        "needs_proxy": False,                # сайт открыт и с зарубежного адреса
        "provider": "kuzstu",                # providers_kuzstu.py — страница группы на девять недель
        "sync": 2,                         # полный обход (html_sync.py) раз в 2 сут.; сбой — в утреннем отчёте
        "features": ["schedule", "groups"],
    },
    "sgups": {
        "id": "sgups",
        "logo": "/app/logos/sgups.png",
        "name": "Сибирский государственный университет путей сообщения",
        "short": "СГУПС",
        "city": "Новосибирск",
        "site_base": "https://www.stu.ru",
        "needs_proxy": False,                # stu.ru открыт с любого адреса
        "provider": "sgups",                 # providers_sgups.py — таблица с датами окнами по три недели
        "features": ["schedule", "groups"],
    },
    "nsuem": {
        "id": "nsuem",
        "logo": "/app/logos/nsuem.png",
        "name": "Новосибирский государственный университет экономики и управления",
        "short": "НГУЭУ",
        "city": "Новосибирск",
        "site_base": "https://rasps.nsuem.ru",
        "needs_proxy": False,                # rasps.nsuem.ru открыт с любого адреса
        "provider": "nsuem",                 # providers_nsuem.py — шаблон на две недели, подгруппы отдельно
        "sync": 2,                         # полный обход (html_sync.py) раз в 2 сут.; сбой — в утреннем отчёте
        "features": ["schedule", "groups"],
    },
    "ngmu": {
        "id": "ngmu",
        "logo": "/app/logos/ngmu.png",
        "name": "Новосибирский государственный медицинский университет",
        "short": "НГМУ",
        "city": "Новосибирск",
        "site_base": "https://ngmu.ru",
        "needs_proxy": False,
        # providers_ngmu.py — снимок семестра из ручных расшифровок PDF (tools/ngmu/ngmu_build.py). Пока
        # лечебное дело, очная форма, 2–4 курс; старшие курсы с календарём циклов — следующим шагом.
        "provider": "ngmu",
        # Оценки — официальный Moodle API (cdo.ngmu.ru, ngmu_eios.py). Справки — официальный личный
        # кабинет ngmu.ru через ССО вуза (ngmu_certificates.py): те же учётные данные, что у ЭИОС,
        # заказ считается удавшимся, только когда заявка реально появилась в кабинете. Частные
        # таблицы — общий механизм study_sheets. Экзаменов и преподавателей отдельным источником
        # у вуза нет — «Скоро».
        "features": ["schedule", "groups", "grades", "certificates", "private_grades"],
    },
    "ngau": {
        "id": "ngau",
        "logo": "/app/logos/ngau.png",
        "name": "Новосибирский государственный аграрный университет",
        "short": "НГАУ",
        "city": "Новосибирск",
        "site_base": "https://edubiotech.ru",     # сайт теперь называется «Университет биотехнологий»
        "needs_proxy": False,
        "provider": "ngau",                  # providers_ngau.py — Excel-файлы вуза, обход раз в неделю
        "sync": 7,                           # полный обход (html_sync.py) раз в неделю; сбой — в утреннем отчёте
        # Включён 20.10.2026. Разбор листов доведён: названия вида «8101,02,03» и «6101-6106» дают все группы,
        # опечатки вуза («1201,1201», «6401-6105») исправляются по кодам в клетках, коды «1,2» — практика
        # нескольких групп. Остались единичные опечатки вуза в кодах («14», «Л │ 4») — пары с ними пропускаются.
        "features": ["schedule", "groups"],
    },
    # ── Томск, Новокузнецк, Новосибирск (добавлены 06.10.2026; обход раз в двое суток) ──
    "tusur": {
        "id": "tusur",
        "logo": "/app/logos/tusur.png",
        "name": "Томский государственный университет систем управления и радиоэлектроники",
        "short": "ТУСУР",
        "city": "Томск",
        "site_base": "https://timetable.tusur.ru",
        "needs_proxy": False,                # открыт с любого адреса
        "provider": "tusur",                 # providers_tusur.py — календарь iCal каждой группы
        "sync": 2,                         # полный обход (html_sync.py) раз в 2 сут.; сбой — в утреннем отчёте
        "features": ["schedule", "groups"],
    },
    "tspu": {
        "id": "tspu",
        "logo": "/app/logos/tspu.png",
        "name": "Томский государственный педагогический университет",
        "short": "ТГПУ",
        "city": "Томск",
        "site_base": "https://timetable.tspu.ru",
        "needs_proxy": False,
        "provider": "tspu",                  # providers_tspu.py — календарь iCal каждой группы
        "sync": 2,                         # полный обход (html_sync.py) раз в 2 сут.; сбой — в утреннем отчёте
        "features": ["schedule", "groups"],
    },
    "sibsiu": {
        "id": "sibsiu",
        "logo": "/app/logos/sibsiu.png",
        "name": "Сибирский государственный индустриальный университет",
        "short": "СибГИУ",
        "city": "Новокузнецк",
        "site_base": "https://www.sibsiu.ru",
        # sibsiu.ru не отвечает адресам дата-центров (наши серверы, общий прокси — таймаут/502).
        # Для обхода с сервера нужен прокси, который до него достаёт: TIMORA_PROXIES_SIBSIU.
        "needs_proxy": True,
        "provider": "sibsiu",                # providers_sibsiu.py — PDF на семестр по курсам
        "sync": 2,                         # полный обход (html_sync.py) раз в 2 сут.; сбой — в утреннем отчёте
        "features": ["schedule", "groups"],
    },
    "rgup": {
        "id": "rgup",
        "logo": "/app/logos/rgup.png",
        "name": "Западно-Сибирский филиал Российского государственного университета правосудия им. В.М. Лебедева",
        "short": "ЗСФ РГУП",
        "city": "Новосибирск",
        "site_base": "https://cloud.mail.ru/public/QikY/MNEL7hD2y",
        "needs_proxy": False,
        "provider": "rgup",                  # providers_rgup.py — PDF и Excel из публичной папки Облака Mail.ru
        "sync": 2,                         # полный обход (html_sync.py) раз в 2 сут.; сбой — в утреннем отчёте
        "features": ["schedule", "groups"],
    },
    # ── Екатеринбург (подключены 11.10.2026; часовой пояс — Екатеринбургский, UTC+5) ──
    "urfu": {
        "id": "urfu",
        "logo": "/app/logos/urfu.png",
        "name": "Уральский федеральный университет имени первого Президента России Б. Н. Ельцина",
        "short": "УрФУ",
        "city": "Екатеринбург",
        "tz": "Asia/Yekaterinburg",
        "site_base": "https://urfu.ru",
        "needs_proxy": False,
        "provider": "urfu",                  # providers_urfu.py — JSON /api/v2/schedule
        "sync": 2,                         # полный обход (html_sync.py) раз в 2 сут.; сбой — в утреннем отчёте
        "features": ["schedule", "groups"],
    },
    "ursmu": {
        "id": "ursmu",
        "logo": "/app/logos/ursmu.png",
        "name": "Уральский государственный горный университет",
        "short": "УГГУ",
        "city": "Екатеринбург",
        "tz": "Asia/Yekaterinburg",
        "site_base": "https://www.ursmu.ru",
        "needs_proxy": False,
        "provider": "ursmu",                 # providers_ursmu.py — JSON страницы расписания, токен формы
        "sync": 2,
        "features": ["schedule", "groups"],
    },
    "usue": {
        "id": "usue",
        "logo": "/app/logos/usue.png",
        "name": "Уральский государственный экономический университет",
        "short": "УрГЭУ",
        "city": "Екатеринбург",
        "tz": "Asia/Yekaterinburg",
        "site_base": "https://www.usue.ru",
        "needs_proxy": False,
        "provider": "usue",                  # providers_usue.py — JSON /schedule/?action=show (медленный сайт)
        "sync": 2,
        "features": ["schedule", "groups"],
    },
    "usfeu": {
        "id": "usfeu",
        "logo": "/app/logos/usfeu.png",
        "name": "Уральский государственный лесотехнический университет",
        "short": "УГЛТУ",
        "city": "Екатеринбург",
        "tz": "Asia/Yekaterinburg",
        "site_base": "https://usfeu.ru",
        "needs_proxy": False,
        "provider": "usfeu",                 # providers_usfeu.py — PDF очной формы с usfeu.ru/sveden/schedule
        "sync": 2,
        "features": ["schedule", "groups"],
    },
    # ТПУ не подключён — нужно решение владельца (06.10.2026). На https://ro-rasp.tpu.ru названия
    # дисциплин на странице зашифрованы (data-encrypt, ключ в meta), PDF «для печати» — две недели
    # по ссылке, которая живёт около часа, а «Открытое API» выдаётся только по заявке на
    # raspisanie@tpu.ru (нужен логин в домене ТПУ). Это явный сигнал вуза против автоматического
    # сбора — защиту не обходим. Пустой features — в списке клиентам вуза нет.
    "tpu": {
        "id": "tpu",
        "logo": "/app/logos/tpu.png",
        "name": "Национальный исследовательский Томский политехнический университет",
        "short": "ТПУ",
        "city": "Томск",
        "site_base": "https://ro-rasp.tpu.ru",
        "needs_proxy": False,
        "provider": "",
        "features": [],
    },
    # Сибстрин ждёт доступа: https://www.sibstrin.ru/timetable/group/ отдаёт капчу Яндекса
    # (SmartCaptcha) вместо расписания, а с зарубежного адреса сайт возвращает 403. Капчу не
    # обходим. Записи хватает, чтобы не искать это заново: public_list() пропускает вузы с
    # пустым features, поэтому в приложении и мини-аппе вуз не появится, пока не будет парсера.
    "sibstrin": {
        "id": "sibstrin",
        "logo": "/app/logos/sibstrin.png",
        "name": "Новосибирский государственный архитектурно-строительный университет (Сибстрин)",
        "short": "НГАСУ (Сибстрин)",
        "city": "Новосибирск",
        "site_base": "https://www.sibstrin.ru",
        "needs_proxy": True,                 # с зарубежного адреса сайт отвечает 403
        "provider": "",
        "features": [],
    },
    # ── Красноярск: обход раз в сутки (html_sync.py); свои прокси — TIMORA_PROXIES_<ID> ──
    "kgii": {
        "id": "kgii",
        "logo": "/app/logos/kgii.png",
        "name": "Сибирский государственный институт искусств имени Дмитрия Хворостовского",
        "short": "СГИИ",
        "city": "Красноярск",
        "tz": "Asia/Krasnoyarsk",
        "site_base": "https://is.kgii.ru",
        "needs_proxy": True,
        "provider": "kgii",                  # providers_kgii.py — JSON api/Rasp по группе, весь семестр
        "sync": 1,
        "features": ["schedule", "groups"],
    },
    "kspu": {
        "id": "kspu",
        "logo": "/app/logos/kspu.png",
        "name": "Красноярский государственный педагогический университет им. В. П. Астафьева",
        "short": "КГПУ",
        "city": "Красноярск",
        "tz": "Asia/Krasnoyarsk",
        "site_base": "https://tt.kspu.ru",
        "needs_proxy": True,
        "provider": "kspu",                  # providers_kspu.py — JSON tablejson, пары по дням
        "sync": 1,
        "features": ["schedule", "groups"],
    },
    "irgups": {
        "id": "irgups",
        "logo": "/app/logos/irgups.png",
        "name": "Красноярский институт железнодорожного транспорта — филиал ИрГУПС",
        "short": "КрИжТ",
        "city": "Красноярск",
        "tz": "Asia/Krasnoyarsk",
        "site_base": "https://table.krsk.irgups.ru",
        "needs_proxy": True,
        "provider": "irgups",                # providers_irgups.py — HTML недельного шаблона, POST с токеном
        "sync": 1,
        "features": ["schedule", "groups"],
    },
    # СФУ: список групп и расписание на edu.sfu-kras.ru. Хост не отвечает ни с одного адреса (15.10),
    # провайдера ещё нет — features пустые, вуз в приложении не появляется.
    "sfu": {
        "id": "sfu",
        "logo": "/app/logos/sfu.png",
        "name": "Сибирский федеральный университет",
        "short": "СФУ",
        "city": "Красноярск",
        "tz": "Asia/Krasnoyarsk",
        "site_base": "https://sfu.ru",
        "needs_proxy": True,
        "provider": "",
        "features": [],
    },
    # ── Сибирь (16.10): СибАДИ — тот же API, что у СГИИ; свои прокси — TIMORA_PROXIES_SIBADI ──
    "sibadi": {
        "id": "sibadi",
        "logo": "/app/logos/sibadi.png",
        "name": "Сибирский государственный автомобильно-дорожный университет (СибАДИ)",
        "short": "СибАДИ",
        "city": "Омск",
        "tz": "Asia/Omsk",
        "site_base": "https://sibadi.org",
        "needs_proxy": True,
        "provider": "sibadi",                # providers_sibadi.py — JSON api/Rasp по группе
        "sync": 1,
        "features": ["schedule", "groups"],
    },
    "nspu": {
        "id": "nspu",
        "logo": "/app/logos/nspu.png",
        "name": "Новосибирский государственный педагогический университет",
        "short": "НГПУ",
        "city": "Новосибирск",
        "tz": "Asia/Novosibirsk",
        "site_base": "https://schedule.nspu.ru",
        "needs_proxy": True,
        "provider": "nspu",                  # providers_nspu.py — HTML: недельная сетка и таблица дат
        "sync": 1,
        "features": ["schedule", "groups"],
    },
    "irgupsirk": {
        "id": "irgupsirk",
        "logo": "/app/logos/irgupsirk.png",
        "name": "Иркутский государственный университет путей сообщения (ИрГУПС)",
        "short": "ИрГУПС",
        "city": "Иркутск",
        "tz": "Asia/Irkutsk",
        "site_base": "https://www.irgups.ru",
        "needs_proxy": True,
        "provider": "irgupsirk",             # providers_irgupsirk.py — форма факультета, страница группы, 14 дней
        "sync": 1,
        "features": ["schedule", "groups"],
    },
    "istu": {
        "id": "istu",
        "logo": "/app/logos/istu.png",
        "name": "Иркутский национальный исследовательский технический университет (ИРНИТУ)",
        "short": "ИРНИТУ",
        "city": "Иркутск",
        "tz": "Asia/Irkutsk",
        "site_base": "https://www.istu.edu",
        "needs_proxy": True,
        "provider": "istu",                  # providers_istu.py — HTML: подразделения, группы, неделя на странице
        "sync": 1,
        "features": ["schedule", "groups"],
    },
}


def get(inst_id: str | None = None) -> dict:
    return INSTITUTIONS.get((inst_id or DEFAULT_INSTITUTION).lower()) or INSTITUTIONS[DEFAULT_INSTITUTION]


def institution_today(inst_id: str | None = None, *, now: datetime | None = None) -> date:
    """«Сегодня» по часам вуза — дата по умолчанию, когда студент не указал день.

    Сервер живёт в UTC, а вузы растянулись от Екатеринбурга (UTC+5) до Иркутска (UTC+8):
    дата по Новосибирску вечером показывала уральским студентам завтрашний день, а ночью
    в Иркутске — вчерашний. now — момент времени для проверки (тесты); наивное время
    считается серверным UTC.
    """
    moment = now if now is not None else datetime.now(timezone.utc)
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=timezone.utc)
    return moment.astimezone(ZoneInfo(get(inst_id).get("tz") or DEFAULT_TZ)).date()


def is_supported(inst_id: str | None) -> bool:
    return (inst_id or DEFAULT_INSTITUTION).lower() in INSTITUTIONS


def connected() -> list[dict]:
    """Вузы, у которых расписание уже работает (features не пусто) — их и считает сайт."""
    return [v for v in INSTITUTIONS.values() if v["features"]]


def cities() -> list[str]:
    """Города подключённых вузов в порядке первого появления в реестре."""
    return list(dict.fromkeys(v.get("city", "Новосибирск") for v in connected()))


def public_list() -> list:
    return [
        {
            "id": v["id"],
            "name": v["name"],
            "short": v["short"],
            "features": v["features"],
            "logo": v.get("logo", ""),
            "city": v.get("city", "Новосибирск"),
            "tz": v.get("tz", "Asia/Novosibirsk"),
            # Клиент по этому полю решает, показывать раздел или заглушку «Скоро».
            "coming_soon": [f for f in ALL_FEATURES if f not in v["features"]],
        }
        for v in INSTITUTIONS.values()
        if v["features"]
    ]
