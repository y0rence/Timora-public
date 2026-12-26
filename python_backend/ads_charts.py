"""A compact dashboard graphic for measured weekly audience."""

import io

from PIL import Image, ImageDraw, ImageFont


def audience_chart(weeks, font_path):
    image = Image.new("RGB", (960, 520), "#17181d")
    draw = ImageDraw.Draw(image)
    def font(size):
        return ImageFont.truetype(font_path, size)

    draw.text((64, 51), "Аудитория Timora", font=font(43), fill="#ffffff")
    draw.text((66, 116), "Активные за завершённые недели", font=font(26), fill="#b9beca")
    levels = [week["people"] if week["days_recorded"] == 7 else None for week in weeks]
    peak = max((value for value in levels if value is not None), default=1) or 1
    for index, (week, value) in enumerate(zip(weeks, levels, strict=True)):
        x = 68 + index * 207
        if value is not None:
            height = max(4, round(value / peak * 203))
            draw.rounded_rectangle((x, 404 - height, x + 134, 404), radius=min(height // 2, 15),
                                   fill="#92eac0" if index == len(weeks) - 1 else "#3d7766")
        else:
            draw.line((x, 404, x + 134, 404), fill="#545661", width=4)
        number = f"{value:,}".replace(",", " ") if value is not None else "—"
        draw.text((x + 67, 170 if value == peak else 378 - (height if value is not None else 0)), number,
                  font=font(25), fill="#ffffff", anchor="ms")
        draw.text((x + 67, 436), f"{week['start']:%d.%m}–{week['end']:%d.%m}", font=font(21), fill="#bdc1cd", anchor="mt")
    output = io.BytesIO()
    image.save(output, "JPEG", quality=90, optimize=True)
    return output.getvalue()


def campaign_chart(days, font_path):
    image = Image.new("RGB", (960, 480), "#17181d")
    draw = ImageDraw.Draw(image)
    def font(size):
        return ImageFont.truetype(font_path, size)
    draw.text((64, 46), "Результаты кампании", font=font(42), fill="#ffffff")
    draw.text((64, 116), "Дата", font=font(23), fill="#b9beca")
    draw.text((480, 116), "Показы", font=font(23), fill="#92eac0", anchor="mt")
    draw.text((790, 116), "Переходы", font=font(23), fill="#b5cbff", anchor="mt")
    if not days:
        draw.text((64, 199), "Первые итоги появятся после завершения дня.", font=font(26), fill="#b9beca")
    for index, (day, views, clicks) in enumerate(days):
        y = 172 + index * 39
        draw.line((64, y - 10, 896, y - 10), fill="#30323b")
        draw.text((64, y), f"{day:%d.%m}", font=font(24), fill="#eaeeee")
        draw.text((480, y), f"{views:,}".replace(",", " "), font=font(24), fill="#92eac0", anchor="mt")
        draw.text((790, y), f"{clicks:,}".replace(",", " "), font=font(24), fill="#b5cbff", anchor="mt")
    output = io.BytesIO()
    image.save(output, "JPEG", quality=90, optimize=True)
    return output.getvalue()
