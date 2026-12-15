#!/usr/bin/env python3
import sys, json, shutil, time
from pathlib import Path

def apply_spec(spec_path: str):
    spec = json.loads(Path(spec_path).read_text(encoding="utf-8"))
    backup_root = Path(".patch_backups") / time.strftime("%Y%m%d_%H%M%S")
    staged = {}

    # 1. Проверяем все патчи в памяти до записи на диск (атомарно)
    for item in spec:
        path = Path(item["file"])
        if not path.exists():
            raise SystemExit(f"[ОШИБКА] Файл не найден: {path}")
        text = staged.get(path, path.read_text(encoding="utf-8"))
        kind = item.get("type", "replace")
        desc = item.get("desc", path.name)

        if kind == "replace":
            old, new = item["old"], item["new"]
            if old not in text:
                if new in text:
                    print(f"  [пропущено, уже применено] {path}: {desc}")
                    continue
                raise SystemExit(f"[ОШИБКА] Не найден фрагмент в {path} ({desc})")
            text = text.replace(old, new, 1)
        elif kind == "replace_between":
            start_m, end_m, new = item["start"], item["end"], item["new"]
            i1 = text.find(start_m)
            if i1 == -1:
                raise SystemExit(f"[ОШИБКА] Не найдено начало блока в {path} ({desc})")
            i2 = text.find(end_m, i1)
            if i2 == -1:
                raise SystemExit(f"[ОШИБКА] Не найден конец блока в {path} ({desc})")
            text = text[:i1] + new + text[i2:]
        else:
            raise SystemExit(f"[ОШИБКА] Неизвестный тип патча: {kind}")

        staged[path] = text
        print(f"  ✓ {path}: {desc}")

    # 2. Создаём бэкап и записываем изменения
    backup_root.mkdir(parents=True, exist_ok=True)
    for path, new_text in staged.items():
        bk = backup_root / path
        bk.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, bk)
        path.write_text(new_text, encoding="utf-8")

    print(f"Готово. Обновлено файлов: {len(staged)} (бэкап: {backup_root})")

if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Использование: scripts/apply_patch.py <patch.json>")
    apply_spec(sys.argv[1])
