"""Полный забор данных СибГУТИ, пока токен жив.

Запускать сразу после того, как в /opt/timora/data/sibsutis_refresh_token положен
свежий токен. Делает три вещи:
  1) тянет план (недельный шаблон на все группы) и расписание сессии;
  2) кладёт снимок обоих в файл — он переживёт и потерю токена, и чистку базы;
  3) прогревает расписание всех групп на несколько недель вперёд.

После этого приложение и мини-апп работают на этих данных даже если токен снова
умрёт: план датами не привязан, поэтому его хватает на весь семестр.
"""
import asyncio, gzip, json, os, sys, time
from datetime import timedelta

sys.path.insert(0, "/opt/timora/app")
import native_api as n

WEEKS = int(os.environ.get("WARM_WEEKS", "4"))
SNAPSHOT_DIR = "/opt/timora/data/snapshots"


async def main():
    print("1) получаю доступ к API вуза")
    # Можно передать готовый access_token: у API нет эндпоинта входа, а разовой
    # выгрузки хватает и короткоживущего токена (примерно 50 минут).
    direct = os.environ.get("ACCESS_TOKEN", "").strip()
    if direct:
        n.ACCESS_TOKEN_STATE["token"] = direct
        n.ACCESS_TOKEN_STATE["expires"] = time.time() + 45 * 60
        token = direct
        print("   использую переданный access_token")
    else:
        token = await n.sibsutis_access_token(force_refresh=True)
        if not token:
            print("   токен не принят источником — данные не обновить")
            return 1
        print("   refresh-токен принят, access получен")

    plan = await n.sibsutis_plan_schedule()
    exams = await n.sibsutis_exam_schedule()
    print(f"   план: {len(plan or [])} строк | сессия: {len(exams or [])} записей")
    if not plan:
        print("   план не пришёл — прерываю")
        return 1

    print("2) сохраняю снимок")
    os.makedirs(SNAPSHOT_DIR, exist_ok=True)
    stamp = time.strftime("%Y%m%d-%H%M")
    path = os.path.join(SNAPSHOT_DIR, f"sibsutis-{stamp}.json.gz")
    with gzip.open(path, "wt", encoding="utf-8") as file:
        json.dump({"savedAt": time.time(), "plan": plan, "exams": exams or []}, file, ensure_ascii=False)
    print(f"   {path} ({os.path.getsize(path) // 1024} КБ)")

    print(f"3) прогреваю расписание всех групп на {WEEKS} нед.")
    groups = [g.name for g in n.merge_groups(n.groups_from_plan(plan))]
    monday = n.current_monday()
    days = 0
    for index, group in enumerate(groups):
        for offset in range(WEEKS * 7):
            day = monday + timedelta(days=offset)
            if day.weekday() == 6:
                continue
            n.set_cached_student_lessons(group, day, n.lessons_for_group(plan, group, day))
            days += 1
        if index % 20 == 19:
            await asyncio.sleep(0.01)
    print(f"   групп: {len(groups)}, дней в кэше: {days}")

    # Отметка, чтобы недельный прогрев не начал сразу заново.
    n.db_set_json(n.WARMUP_KEY, {"at": time.time()})
    print("готово")
    return 0


sys.exit(asyncio.run(main()))
