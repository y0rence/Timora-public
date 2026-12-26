#!/usr/bin/env python3
"""Изменение настроек Timora на работающем сервере.

Значения кладутся в базу и перекрывают /etc/timora/timora.env. Перезапуск не нужен:
сервер перечитывает их раз в 15 секунд, приложение и мини-апп подхватывают следом.

    python3 timora_config.py                       — показать текущие значения
    python3 timora_config.py AI_LIMIT 150          — задать
    python3 timora_config.py AI_LIMIT              — сбросить к значению из env
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import runtime_config

runtime_config.DB_PATH = os.environ.get("DB_PATH", "/opt/timora/data/native.sqlite3")


def show() -> None:
    print("  Настройки, которые можно менять на ходу:\n")
    for key, info in runtime_config.snapshot().items():
        print(f"   {key:<22} {info['value'] or '—':<28} [{info['source']}]")
        print(f"   {'':<22} {info['title']}")


def main() -> int:
    if len(sys.argv) == 1:
        show()
        return 0
    key = sys.argv[1].upper()
    if key not in runtime_config.ALLOWED:
        print(f"  Ключ {key} менять нельзя. Доступные:")
        for name, title in runtime_config.ALLOWED.items():
            print(f"   {name:<22} {title}")
        return 1
    value = " ".join(sys.argv[2:])
    if not runtime_config.set(key, value):
        print("  Не удалось записать — проверьте DB_PATH")
        return 1
    print(f"  {key} = {value or '(сброшено к значению из env)'}")
    print("  Применится в течение 15 секунд, перезапуск не нужен.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
