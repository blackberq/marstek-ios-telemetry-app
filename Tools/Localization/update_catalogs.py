#!/usr/bin/env python3
"""Regenerates the String Catalogs (en source + ru + uk) from the keys the compiler extracted.

Usage (after a build with SWIFT_EMIT_LOC_STRINGS=YES):
    python3 Tools/Localization/update_catalogs.py build/DerivedData

Writes:
    Shared/Localizable.xcstrings                                   (app + widget)
    Shared/InfoPlist.xcstrings                                     (Info.plist strings)
    Packages/MarstekKit/Sources/MarstekKit/Resources/Localizable.xcstrings
Fails if a key has no translation, so new UI strings can't ship untranslated.
"""
import glob
import json
import os
import sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), "..", ".."))

# key: (Russian, Ukrainian)
T = {
    "24 h average": ("среднее за 24 ч", "середнє за 24 год"),
    "Autonomy": ("Автономность", "Автономність"),
    "Energy above the discharge reserve divided by the current load: the battery's discharge, otherwise the home's load from the CT meter, otherwise the average discharge of the last 24 hours. Limited to the battery's 2.5 kW output.":
        ("Энергия выше резерва разряда, делённая на текущую нагрузку: разряд батареи, иначе нагрузка дома по счётчику CT, иначе средний разряд за последние 24 часа. С учётом максимальной мощности батареи 2,5 кВт.",
         "Енергія понад резерв розряду, поділена на поточне навантаження: розряд батареї, інакше навантаження дому за лічильником CT, інакше середній розряд за останні 24 години. З урахуванням максимальної потужності батареї 2,5 кВт."),
    "Full in": ("Полный заряд через", "Повний заряд через"),
    "Lasts %@ at %@": ("Хватит на %1$@ при %2$@", "Вистачить на %1$@ при %2$@"),
    "Reserve reached": ("Достигнут резерв", "Досягнуто резерву"),
    "Runtime": ("Автономность", "Автономність"),
    "Runtime at current load": ("Хватит при текущей нагрузке", "Вистачить при поточному навантаженні"),
    "current discharge": ("текущий разряд", "поточний розряд"),
    "current home load": ("текущее потребление дома", "поточне споживання дому"),
    "%@ cycles": ("Циклов: %@", "Циклів: %@"),
    "%@ of %@": ("%1$@ из %2$@", "%1$@ з %2$@"),
    "%@ — showing data from %@": ("%1$@ — данные от %2$@", "%1$@ — дані від %2$@"),
    "%lld ms": ("%lld мс", "%lld мс"),
    "* Estimated from voltage × current or the AC ports.": ("* Оценено по напряжению × току или по AC-портам.", "* Оцінено за напругою × струмом або за AC-портами."),
    "Not discharging": ("Не разряжается", "Не розряджається"),
    # Power outages
    "Add outage period": ("Добавить период", "Додати період"),
    "Add your outage schedule in Settings.": ("Добавьте график отключений в Настройках.", "Додайте графік відключень у Налаштуваннях."),
    "Change": ("Изменить", "Змінити"),
    "Emergency shutdowns: the schedule doesn't apply.": ("Аварийные отключения: график не действует.", "Аварійні відключення: графік не діє."),
    "Temperature unit": ("Единица температуры", "Одиниця температури"),
    "The schedule doesn't apply: the power can go off at any time.": ("График не действует: свет могут выключить в любой момент.", "Графік не діє: світло можуть вимкнути будь-коли."),
    "Emergency shutdowns": ("Аварийные отключения", "Аварійні відключення"),
    "Enter manually": ("Вручную", "Вручну"),
    "Group": ("Группа", "Група"),
    "Group %@": ("Группа %@", "Група %@"),
    "Kyiv · YASNO (DTEK)": ("Киев · YASNO (ДТЭК)", "Київ · YASNO (ДТЕК)"),
    "Loading schedule…": ("Загрузка графика…", "Завантаження графіка…"),
    "No outages": ("Без отключений", "Без відключень"),
    "Not published yet": ("Ещё не опубликован", "Ще не опубліковано"),
    "Save to load this group's schedule.": ("Сохраните, чтобы загрузить график этой группы.", "Збережіть, щоб завантажити графік цієї групи."),
    "Schedule": ("График", "Графік"),
    "The published schedule of DTEK Kyiv Electric Networks, from YASNO's public data (unofficial use; updated every 30 minutes while the app is open). Schedules are informational and can change without notice. Find your group on yasno.ua by your address.":
        ("Опубликованный график ДТЭК Киевские электросети из открытых данных YASNO (неофициально; обновляется каждые 30 минут, пока приложение открыто). Графики носят информационный характер и могут меняться без предупреждения. Свою группу можно найти на yasno.ua по адресу.",
         "Опублікований графік ДТЕК Київські електромережі з відкритих даних YASNO (неофіційно; оновлюється кожні 30 хвилин, поки застосунок відкритий). Графіки мають інформаційний характер і можуть змінюватися без попередження. Свою групу можна знайти на yasno.ua за адресою."),
    "The schedule couldn't be loaded.": ("Не удалось загрузить график.", "Не вдалося завантажити графік."),
    "Tomorrow": ("Завтра", "Завтра"),
    "Try again": ("Повторить", "Спробувати ще"),
    "Battery's raw answers": ("Исходные ответы батареи", "Вихідні відповіді батареї"),
    "Copied": ("Скопировано", "Скопійовано"),
    "Copy raw answers": ("Скопировать ответы", "Скопіювати відповіді"),
    "Exactly what the battery sent the last time each method answered. If a value looks wrong or is missing in the app, send this text along.":
        ("Ровно то, что батарея прислала в последнем ответе на каждый запрос. Если значение в приложении неверное или отсутствует, приложите этот текст.",
         "Саме те, що батарея надіслала в останній відповіді на кожен запит. Якщо значення в застосунку хибне або відсутнє, додайте цей текст."),
    "Charging power": ("Мощность заряда", "Потужність заряду"),
    "Full at": ("Полная в", "Повна о"),
    "Lasts": ("Хватит на", "Вистачить на"),
    "Reserve": ("Резерв", "Резерв"),
    "State": ("Состояние", "Стан"),
    "Time to full": ("До полной", "До повної"),
    "Usable now": ("Доступно сейчас", "Доступно зараз"),
    "above the reserve": ("сверх резерва", "понад резерв"),
    "Stored": ("Запасено", "Запасено"),
    "The battery's firmware doesn't report voltage and current (Bat.GetStatus). Settings › Diagnostics shows its raw answer.":
        ("Прошивка батареи не сообщает напряжение и ток (Bat.GetStatus). Её исходный ответ — в Настройки › Диагностика.",
         "Прошивка батареї не повідомляє напругу та струм (Bat.GetStatus). Її вихідна відповідь — у Налаштування › Діагностика."),
    "Can't estimate": ("Не удаётся оценить", "Не вдається оцінити"),
    "The battery doesn't report its charge level or capacity, so the time can't be estimated.":
        ("Батарея не сообщает уровень заряда или ёмкость, поэтому время оценить нельзя.",
         "Батарея не повідомляє рівень заряду або ємність, тож час оцінити неможливо."),
    "Daily periods without grid power, e.g. from your utility's schedule. Venus shows whether the battery lasts until the power is back at the current consumption, and how much to reduce the load if it doesn't.":
        ("Ежедневные периоды без света, например из графика вашего облэнерго. Venus покажет, хватит ли батареи до включения света при текущем потреблении и на сколько снизить нагрузку, если нет.",
         "Щоденні періоди без світла, наприклад з графіка вашого обленерго. Venus покаже, чи вистачить батареї до увімкнення світла за поточного споживання і на скільки зменшити навантаження, якщо ні."),
    "Empty at %@": ("Сядет в %@", "Сяде о %@"),
    "From": ("С", "З"),
    "Group or note": ("Группа или заметка", "Група або нотатка"),
    "Lasts until %@": ("Хватит до %@", "Вистачить до %@"),
    "Lasts until power returns": ("Хватит до включения света", "Вистачить до світла"),
    "No outage in the next 24 hours": ("Отключений в ближайшие 24 часа нет", "Відключень найближчі 24 години немає"),
    "No outage scheduled": ("Отключения не запланированы", "Відключення не заплановані"),
    "Outage": ("Отключение", "Відключення"),
    "Outage %@–%@": ("Без света %1$@–%2$@", "Без світла %1$@–%2$@"),
    "Outage at %@": ("Отключение в %@", "Відключення о %@"),
    "Plan for outages": ("Учитывать отключения", "Враховувати відключення"),
    "Power back at %@": ("Свет в %@", "Світло о %@"),
    "Power outage": ("Отключение света", "Відключення світла"),
    "Power outages": ("Отключения света", "Відключення світла"),
    "Reduce the load by about %@ to last until %@.": ("Уменьшите нагрузку примерно на %1$@, чтобы хватило до %2$@.", "Зменште навантаження приблизно на %1$@, щоб вистачило до %2$@."),
    "Runs out at": ("Сядет в", "Сяде о"),
    "Short by %@": ("Не хватит %@", "Бракує %@"),
    "Spare %@": ("Запас %@", "Запас %@"),
    "The battery isn't discharging and no consumption is known yet, so there's nothing to estimate from.":
        ("Батарея не разряжается, а потребление пока неизвестно, поэтому оценить не из чего.",
         "Батарея не розряджається, а споживання поки невідоме, тож оцінити нема з чого."),
    "To": ("До", "До"),
    "When the battery runs out and whether it lasts until the power is back.": ("Когда сядет батарея и хватит ли её до включения света.", "Коли сяде батарея і чи вистачить її до увімкнення світла."),
    "e.g. Group 19.1": ("например, Группа 19.1", "наприклад, Група 19.1"),
    "AC power": ("Мощность AC", "Потужність AC"),
    "Active": ("Активно", "Активно"),
    "Advanced": ("Дополнительно", "Додатково"),
    "Allow Local Network for Venus.": ("Разрешите Venus доступ к локальной сети.", "Дозвольте Venus доступ до локальної мережі."),
    "App Group": ("App Group", "App Group"),
    "Attempt": ("Попытка", "Спроба"),
    "Automatic": ("Автоматически", "Автоматично"),
    "Averages": ("Средние значения", "Середні значення"),
    "Backup socket": ("Резервная розетка", "Резервна розетка"),
    "Backup socket, lifetime": ("Резервная розетка, всего", "Резервна розетка, усього"),
    "Balanced": ("Баланс", "Баланс"),
    "Base": ("База", "База"),
    "Battery": ("Батарея", "Батарея"),
    "Battery health": ("Состояние батареи", "Стан батареї"),
    "Battery not responding": ("Батарея не отвечает", "Батарея не відповідає"),
    "Battery power": ("Мощность батареи", "Потужність батареї"),
    "Battery share": ("Доля батареи", "Частка батареї"),
    "Battery share of home demand": ("Доля батареи в потреблении дома", "Частка батареї в споживанні дому"),
    "Battery status with the last 24 hours of charge.": ("Состояние батареи и заряд за последние 24 часа.", "Стан батареї та заряд за останні 24 години."),
    "CT meter": ("Счётчик CT", "Лічильник CT"),
    "Cancelled": ("Отменено", "Скасовано"),
    "Charge / discharge allowed": ("Заряд / разряд разрешён", "Заряд / розряд дозволено"),
    "Charged": ("Заряжено", "Заряджено"),
    "Charged per day": ("Заряд в день", "Заряд на день"),
    "Charged today": ("Заряжено сегодня", "Заряджено сьогодні"),
    "Charged, lifetime": ("Заряжено, всего", "Заряджено, усього"),
    "Charging": ("Заряжается", "Заряджається"),
    "Charging allowed": ("Заряд разрешён", "Заряд дозволено"),
    "Charging state": ("Состояние заряда", "Стан заряджання"),
    "Charts fill in as the app records history.": ("Графики заполнятся по мере записи истории.", "Графіки заповняться в міру запису історії."),
    "Clear log": ("Очистить журнал", "Очистити журнал"),
    "Cold": ("Холодно", "Холодно"),
    "Connect to your home Wi‑Fi.": ("Подключитесь к домашней Wi‑Fi.", "Підключіться до домашньої Wi‑Fi."),
    "Connect your Venus E": ("Подключите Venus E", "Підключіть Venus E"),
    "Connected": ("Подключён", "Підключено"),
    "Connected to %@": ("Подключено к %@", "Підключено до %@"),
    "Copy": ("Копировать", "Копіювати"),
    "Current": ("Ток", "Струм"),
    "Cycles": ("Циклы", "Цикли"),
    "Data sharing": ("Общие данные", "Спільні дані"),
    "Data unavailable": ("Нет данных", "Немає даних"),
    "Day": ("День", "День"),
    "Days with data": ("Дней с данными", "Днів з даними"),
    "Decoded snapshot": ("Расшифрованные данные", "Розшифровані дані"),
    "Delete history": ("Удалить историю", "Видалити історію"),
    "Delete recorded history?": ("Удалить записанную историю?", "Видалити записану історію?"),
    "Device": ("Устройство", "Пристрій"),
    "Device error %lld": ("Ошибка устройства %lld", "Помилка пристрою %lld"),
    "Diagnostics": ("Диагностика", "Діагностика"),
    "Discharge reserve": ("Резерв разряда", "Резерв розряду"),
    "Discharged": ("Отдано", "Віддано"),
    "Discharged per day": ("Отдано в день", "Віддано на день"),
    "Discharged today": ("Отдано сегодня", "Віддано сьогодні"),
    "Discharged, lifetime": ("Отдано, всего", "Віддано, усього"),
    "Discharging": ("Разряжается", "Розряджається"),
    "Discharging allowed": ("Разряд разрешён", "Розряд дозволено"),
    "Done": ("Готово", "Готово"),
    "Duration": ("Длительность", "Тривалість"),
    "Efficiency": ("КПД", "ККД"),
    "Enable **Open API** for the battery in the Marstek app.": ("Включите **Open API** для батареи в приложении Marstek.", "Увімкніть **Open API** для батареї в застосунку Marstek."),
    "Enable Open API via Bluetooth": ("Включить Open API по Bluetooth", "Увімкнути Open API через Bluetooth"),
    "Energy": ("Энергия", "Енергія"),
    "Energy charged and discharged today.": ("Энергия, принятая и отданная сегодня.", "Енергія, прийнята та віддана сьогодні."),
    "Energy counter unit": ("Единица счётчиков", "Одиниця лічильників"),
    "Energy meter": ("Счётчик энергии", "Лічильник енергії"),
    "Energy per day": ("Энергия по дням", "Енергія по днях"),
    "Energy today": ("Энергия сегодня", "Енергія сьогодні"),
    "Enter a valid IPv4 address such as 192.168.1.50.": ("Введите корректный IPv4-адрес, например 192.168.1.50.", "Введіть коректну IPv4-адресу, наприклад 192.168.1.50."),
    "Enter that IP in Settings while on your home Wi‑Fi.": ("Введите этот IP в Настройках, находясь в домашней Wi‑Fi.", "Введіть цю IP у Налаштуваннях, перебуваючи в домашній Wi‑Fi."),
    "Enter your battery's IP address in Settings.": ("Введите IP-адрес батареи в Настройках.", "Введіть IP-адресу батареї в Налаштуваннях."),
    "Enter your battery's IP address.": ("Введите IP-адрес батареи.", "Введіть IP-адресу батареї."),
    "Environment": ("Окружение", "Оточення"),
    "Equivalent cycles": ("Эквивалентные циклы", "Еквівалентні цикли"),
    "Error": ("Ошибка", "Помилка"),
    "Errors only": ("Только ошибки", "Лише помилки"),
    "Estimate": ("Прогноз", "Прогноз"),
    "Excellent": ("Отличный", "Відмінний"),
    "Exported, lifetime": ("Экспорт, всего", "Експорт, усього"),
    "Exporting": ("Экспорт", "Експорт"),
    "Fair": ("Средний", "Середній"),
    "Firmware": ("Прошивка", "Прошивка"),
    "From grid": ("Из сети", "З мережі"),
    "Full in %@": ("Полный заряд через %@", "Повний заряд через %@"),
    "Give the battery a **fixed IP** in your router.": ("Назначьте батарее **постоянный IP** в роутере.", "Призначте батареї **постійну IP** у роутері."),
    "Good": ("Хороший", "Добрий"),
    "Grid": ("Сеть", "Мережа"),
    "Grid port": ("Порт сети", "Порт мережі"),
    "Hardware": ("Аппаратная версия", "Апаратна версія"),
    "Hardware / scaling": ("Версия / масштаб", "Версія / масштаб"),
    "Health": ("Состояние", "Стан"),
    "Help": ("Помощь", "Довідка"),
    "Highlights": ("Главное", "Головне"),
    "History": ("История", "Історія"),
    "History appears after a few refreshes.": ("История появится после нескольких обновлений.", "Історія з'явиться після кількох оновлень."),
    "History is recorded on this iPhone while the app is open and when widgets refresh. Energy comes from the battery's counters where available, otherwise it is estimated from power.":
        ("История записывается на этом iPhone, пока открыто приложение и при обновлении виджетов. Энергия берётся из счётчиков батареи, а если их нет — оценивается по мощности.",
         "Історія записується на цьому iPhone, поки відкрито застосунок і під час оновлення віджетів. Енергія береться з лічильників батареї, а якщо їх немає — оцінюється за потужністю."),
    "Home": ("Дом", "Дім"),
    "Home grid power": ("Мощность на вводе дома", "Потужність на вводі дому"),
    "Host": ("Хост", "Хост"),
    "Hot": ("Жарко", "Гаряче"),
    "IP address": ("IP-адрес", "IP-адреса"),
    "IP reported": ("IP устройства", "IP пристрою"),
    "Idle": ("Ожидание", "Очікування"),
    "Imported, lifetime": ("Импорт, всего", "Імпорт, усього"),
    "Importing": ("Импорт", "Імпорт"),
    "Invalid IP address": ("Неверный IP-адрес", "Невірна IP-адреса"),
    "Invert battery power sign": ("Инвертировать знак мощности батареи", "Інвертувати знак потужності батареї"),
    "Invert grid power sign": ("Инвертировать знак мощности сети", "Інвертувати знак потужності мережі"),
    "Keep the app open for a few minutes or add a widget — statistics build up automatically.":
        ("Подержите приложение открытым несколько минут или добавьте виджет — статистика накопится автоматически.",
         "Потримайте застосунок відкритим кілька хвилин або додайте віджет — статистика накопичиться автоматично."),
    "Kept on this iPhone for 35 days: one point per minute for the last two days, 15-minute averages before that.":
        ("Хранится на этом iPhone 35 дней: точка в минуту за последние два дня, ранее — средние за 15 минут.",
         "Зберігається на цьому iPhone 35 днів: точка щохвилини за останні два дні, раніше — середні за 15 хвилин."),
    "Kind": ("Тип", "Тип"),
    "Language": ("Язык", "Мова"),
    "Last %lld entries from the app and the widget.": ("Последние записи (%lld) из приложения и виджета.", "Останні записи (%lld) із застосунку та віджета."),
    "Last 24 hours": ("Последние 24 часа", "Останні 24 години"),
    "Last 30 days": ("Последние 30 дней", "Останні 30 днів"),
    "Last 7 days": ("Последние 7 дней", "Останні 7 днів"),
    "Last attempt": ("Последняя попытка", "Остання спроба"),
    "Last error": ("Последняя ошибка", "Остання помилка"),
    "Lifetime": ("За всё время", "За весь час"),
    "Live": ("Онлайн", "Онлайн"),
    "Load": ("Нагрузка", "Навантаження"),
    "Net load": ("Потребление", "Споживання"),
    "Surplus": ("Излишек", "Надлишок"),
    "Local Network access off": ("Нет доступа к локальной сети", "Немає доступу до локальної мережі"),
    "Marstek battery monitor": ("Монитор батареи Marstek", "Монітор батареї Marstek"),
    "Measured by the CT clamp at your home's grid connection. Values are valid in Auto and AI mode.":
        ("Измеряется токовыми клещами CT на вводе в дом. Значения актуальны в режимах Auto и AI.",
         "Вимірюється струмовими кліщами CT на вводі в дім. Значення актуальні в режимах Auto та AI."),
    "Method": ("Метод", "Метод"),
    "Mode": ("Режим", "Режим"),
    "Model": ("Модель", "Модель"),
    "Month": ("Месяц", "Місяць"),
    "No": ("Нет", "Ні"),
    "No data yet": ("Пока нет данных", "Поки немає даних"),
    "No flow": ("Нет потока", "Немає потоку"),
    "No history yet": ("Истории пока нет", "Історії поки немає"),
    "No requests yet.": ("Запросов пока нет.", "Запитів поки немає."),
    "No telemetry yet": ("Телеметрии пока нет", "Телеметрії поки немає"),
    "Normal": ("Норма", "Норма"),
    "Not available (local only)": ("Недоступно (только локально)", "Недоступно (лише локально)"),
    "Not connected": ("Не подключён", "Не підключено"),
    "Not on home Wi‑Fi": ("Не в домашней Wi‑Fi", "Не в домашній Wi‑Fi"),
    "Not reported": ("Нет данных", "Немає даних"),
    "Off-grid": ("Автономно", "Автономно"),
    "Offline": ("Офлайн", "Офлайн"),
    "Only one local API client should talk to the battery at a time. Pause Home Assistant or Homey integrations if readings are flaky.":
        ("С батареей одновременно должен работать только один локальный API-клиент. Если данные нестабильны, приостановите интеграции Home Assistant или Homey.",
         "З батареєю одночасно має працювати лише один локальний API-клієнт. Якщо дані нестабільні, призупиніть інтеграції Home Assistant або Homey."),
    "Open API port closed": ("Порт Open API закрыт", "Порт Open API закрито"),
    "Open app to set up": ("Откройте приложение для настройки", "Відкрийте застосунок для налаштування"),
    "Operating mode": ("Режим работы", "Режим роботи"),
    "Origin": ("Источник", "Джерело"),
    "Overview": ("Обзор", "Огляд"),
    "Peak charge": ("Пик заряда", "Пік заряду"),
    "Peak discharge": ("Пик разряда", "Пік розряду"),
    "Period": ("Период", "Період"),
    "Phase %@": ("Фаза %@", "Фаза %@"),
    "Power": ("Мощность", "Потужність"),
    "Power flow": ("Потоки энергии", "Потоки енергії"),
    "Rated": ("Номинал", "Номінал"),
    "Rated capacity": ("Номинальная ёмкость", "Номінальна ємність"),
    "Read-only: this app never changes battery settings.": ("Только чтение: приложение никогда не меняет настройки батареи.", "Лише читання: застосунок ніколи не змінює налаштувань батареї."),
    "Reading battery…": ("Читаю данные батареи…", "Зчитую дані батареї…"),
    "Recorded samples": ("Записано точек", "Записано точок"),
    "Refresh now": ("Обновить сейчас", "Оновити зараз"),
    "Reload widgets": ("Обновить виджеты", "Оновити віджети"),
    "Remaining": ("Остаток", "Залишок"),
    "Remaining energy": ("Остаток энергии", "Залишок енергії"),
    "Request id": ("ID запроса", "ID запиту"),
    "Requests (newest first)": ("Запросы (сначала новые)", "Запити (спочатку нові)"),
    "Reserve in %@": ("До резерва %@", "До резерву %@"),
    "Response time": ("Время ответа", "Час відповіді"),
    "Result": ("Результат", "Результат"),
    "Retry": ("Повторить", "Повторити"),
    "Round-trip efficiency": ("КПД цикла", "ККД циклу"),
    "SOC": ("SOC", "SOC"),
    "SOC range": ("Диапазон SOC", "Діапазон SOC"),
    "Save": ("Сохранить", "Зберегти"),
    "Segment": ("Сегмент", "Сегмент"),
    "Selected": ("Выбрано", "Вибрано"),
    "Sends a read-only Marstek.GetDevice request. Nothing on the battery is changed.":
        ("Отправляет запрос Marstek.GetDevice только для чтения. На батарее ничего не меняется.",
         "Надсилає запит Marstek.GetDevice лише для читання. На батареї нічого не змінюється."),
    "Set up battery": ("Настроить батарею", "Налаштувати батарею"),
    "Set up the battery in Settings to see live values.": ("Настройте батарею в Настройках, чтобы видеть текущие значения.", "Налаштуйте батарею в Налаштуваннях, щоб бачити поточні значення."),
    "Settings": ("Настройки", "Налаштування"),
    "Shared with widget": ("Общая с виджетом", "Спільна з віджетом"),
    "Signal": ("Сигнал", "Сигнал"),
    "Solar input": ("Солнечный вход", "Сонячний вхід"),
    "Source": ("Источник", "Джерело"),
    "State of charge": ("Уровень заряда", "Рівень заряду"),
    "State of charge and battery power.": ("Уровень заряда и мощность батареи.", "Рівень заряду та потужність батареї."),
    "State of charge, last 24 hours": ("Уровень заряда за последние 24 часа", "Рівень заряду за останні 24 години"),
    "Statistics": ("Статистика", "Статистика"),
    "Statistics start again from zero. Data on the battery is not affected.": ("Статистика начнётся заново. Данные на батарее не затрагиваются.", "Статистика почнеться заново. Дані на батареї не змінюються."),
    "Summary": ("Сводка", "Підсумок"),
    "Tap to open the app.": ("Нажмите, чтобы открыть приложение.", "Торкніться, щоб відкрити застосунок."),
    "Target": ("Цель", "Ціль"),
    "Telemetry": ("Телеметрия", "Телеметрія"),
    "Temperature": ("Температура", "Температура"),
    "Test connection": ("Проверить подключение", "Перевірити підключення"),
    "The API doesn't document signs or counter units. By default positive battery power means charging and positive grid power means drawing from the grid. Change the counter unit if lifetime energy looks 10× or 100× off. The reserve is the SOC where discharging stops (Marstek default 12 %), used for time estimates.":
        ("В API не описаны знаки и единицы счётчиков. По умолчанию положительная мощность батареи — заряд, положительная мощность сети — потребление из сети. Измените единицу счётчиков, если энергия за всё время отличается в 10 или 100 раз. Резерв — уровень заряда, на котором разряд останавливается (у Marstek по умолчанию 12 %), используется для прогноза времени.",
         "В API не описано знаків та одиниць лічильників. За замовчуванням додатна потужність батареї — заряд, додатна потужність мережі — споживання з мережі. Змініть одиницю лічильників, якщо енергія за весь час відрізняється в 10 або 100 разів. Резерв — рівень заряду, на якому розряд зупиняється (у Marstek за замовчуванням 12 %), використовується для прогнозу часу."),
    "The App Group isn't provisioned, so widgets can't see these settings. See README › App Group fallback.":
        ("App Group не подключена, поэтому виджеты не видят эти настройки. См. README › App Group fallback.",
         "App Group не підключено, тому віджети не бачать ці налаштування. Див. README › App Group fallback."),
    "The address isn't valid (%@). Use the battery's IPv4 address, e.g. 192.168.1.50, and port 30000.":
        ("Адрес некорректен (%@). Укажите IPv4-адрес батареи, например 192.168.1.50, и порт 30000.",
         "Адреса некоректна (%@). Вкажіть IPv4-адресу батареї, наприклад 192.168.1.50, і порт 30000."),
    "The battery didn't answer. Check the IP address and port, make sure Open API is enabled in the Marstek app and that this iPhone is on the same Wi‑Fi. If another local API client (Home Assistant, Homey) is running, pause it and try again.":
        ("Батарея не ответила. Проверьте IP-адрес и порт, убедитесь, что Open API включён в приложении Marstek, а iPhone подключён к той же Wi‑Fi. Если работает другой локальный API-клиент (Home Assistant, Homey), приостановите его и попробуйте снова.",
         "Батарея не відповіла. Перевірте IP-адресу та порт, переконайтеся, що Open API увімкнено в застосунку Marstek, а iPhone підключено до тієї ж Wi‑Fi. Якщо працює інший локальний API-клієнт (Home Assistant, Homey), призупиніть його та спробуйте знову."),
    "The battery rejected the request. The UDP port is probably wrong or Open API is disabled in the Marstek app.":
        ("Батарея отклонила запрос. Вероятно, указан неверный UDP-порт или Open API выключен в приложении Marstek.",
         "Батарея відхилила запит. Імовірно, вказано неправильний UDP-порт або Open API вимкнено в застосунку Marstek."),
    "The battery reported an error: %@ (code %lld).": ("Батарея сообщила об ошибке: %1$@ (код %2$lld).", "Батарея повідомила про помилку: %1$@ (код %2$lld)."),
    "The battery sent an unexpected response: %@. See Diagnostics for the raw data.":
        ("Батарея прислала неожиданный ответ: %@. Исходные данные — в Диагностике.",
         "Батарея надіслала неочікувану відповідь: %@. Вихідні дані — у Діагностиці."),
    "The battery's fixed LAN address and the Open API port set in the Marstek app (default 30000).":
        ("Постоянный адрес батареи в локальной сети и порт Open API из приложения Marstek (по умолчанию 30000).",
         "Постійна адреса батареї в локальній мережі та порт Open API із застосунку Marstek (за замовчуванням 30000)."),
    "The port must be a number between 1 and 65535.": ("Порт — число от 1 до 65535.", "Порт — число від 1 до 65535."),
    "The request was cancelled.": ("Запрос отменён.", "Запит скасовано."),
    "Time": ("Время", "Час"),
    "Timestamp": ("Время", "Час"),
    "To grid": ("В сеть", "У мережу"),
    "To home": ("В дом", "У дім"),
    "Today": ("Сегодня", "Сьогодні"),
    "UDP port": ("UDP-порт", "UDP-порт"),
    "Unavailable": ("Недоступно", "Недоступно"),
    "Unexpected response": ("Неожиданный ответ", "Неочікувана відповідь"),
    "Unknown": ("Неизвестно", "Невідомо"),
    "Updated %@": ("Обновлено %@", "Оновлено %@"),
    "Venus": ("Venus", "Venus"),
    "Version": ("Версия", "Версія"),
    "Voltage": ("Напряжение", "Напруга"),
    "Voltage, current, temperature and signal.": ("Напряжение, ток, температура и сигнал.", "Напруга, струм, температура та сигнал."),
    "Weak": ("Слабый", "Слабкий"),
    "Week": ("Неделя", "Тиждень"),
    "Where energy is going: grid, home and battery.": ("Куда идёт энергия: сеть, дом и батарея.", "Куди йде енергія: мережа, дім і батарея."),
    "Widgets": ("Виджеты", "Віджети"),
    "Widgets refresh about every 15 minutes and only on your home network; outside it they show the last reading.":
        ("Виджеты обновляются примерно раз в 15 минут и только в домашней сети; вне её показывают последние данные.",
         "Віджети оновлюються приблизно раз на 15 хвилин і лише в домашній мережі; поза нею показують останні дані."),
    "Wi‑Fi": ("Wi‑Fi", "Wi‑Fi"),
    "Wi‑Fi MAC": ("MAC Wi‑Fi", "MAC Wi‑Fi"),
    "Yes": ("Да", "Так"),
    "Yesterday": ("Вчера", "Учора"),
    "Your home network isn't reachable (%@). The battery can only be read over your home Wi‑Fi or a VPN to it.":
        ("Домашняя сеть недоступна (%@). Батарею можно читать только через домашнюю Wi‑Fi или VPN к ней.",
         "Домашня мережа недоступна (%@). Батарею можна читати лише через домашню Wi‑Fi або VPN до неї."),
    "Zero": ("Ноль", "Нуль"),
    "estimated": ("оценка", "оцінка"),
    "iOS is blocking access to your home network. If a permission prompt just appeared, tap Allow and retry. Otherwise enable it in Settings › Privacy & Security › Local Network.":
        ("iOS блокирует доступ к домашней сети. Если только что появился запрос — нажмите «Разрешить» и повторите. Иначе включите доступ в Настройки › Конфиденциальность и безопасность › Локальная сеть.",
         "iOS блокує доступ до домашньої мережі. Якщо щойно з'явився запит — торкніться «Дозволити» і повторіть. Інакше увімкніть доступ у Параметри › Приватність і безпека › Локальна мережа."),
    "just now": ("только что", "щойно"),
    "retry": ("повтор", "повтор"),
}

INFO_PLIST = {
    "CFBundleDisplayName": ("Venus", "Venus", "Venus"),
    "CFBundleName": ("Venus", "Venus", "Venus"),
    "NSLocalNetworkUsageDescription": (
        "Venus reads your Marstek battery's status directly over your home Wi‑Fi using the battery's Open API.",
        "Venus считывает состояние батареи Marstek напрямую через домашнюю Wi‑Fi с помощью Open API батареи.",
        "Venus зчитує стан батареї Marstek напряму через домашню Wi‑Fi за допомогою Open API батареї.",
    ),
}


def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}


def catalog(keys, missing):
    strings = {}
    for key in sorted(keys):
        if key not in T:
            missing.add(key)
            continue
        ru, uk = T[key]
        strings[key] = {"localizations": {"ru": unit(ru), "uk": unit(uk)}}
    return {"sourceLanguage": "en", "strings": strings, "version": "1.0"}


def main():
    derived = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build", "DerivedData")
    per_target = {}
    for path in glob.glob(os.path.join(derived, "**", "*.stringsdata"), recursive=True):
        target = path.split(".build/Objects-normal")[0].split("/")[-1]
        data = json.load(open(path))
        for table, entries in data.get("tables", {}).items():
            if table != "Localizable":
                continue
            per_target.setdefault(target, set()).update(entry["key"] for entry in entries)

    kit_keys = set().union(*(v for k, v in per_target.items() if k.startswith("MarstekKit")))
    app_keys = set().union(*(v for k, v in per_target.items() if not k.startswith("MarstekKit")))
    if not app_keys:
        sys.exit("No extracted strings found. Build first (SWIFT_EMIT_LOC_STRINGS=YES).")

    missing = set()
    outputs = {
        os.path.join(ROOT, "Shared", "Localizable.xcstrings"): catalog(app_keys, missing),
        os.path.join(ROOT, "Packages", "MarstekKit", "Sources", "MarstekKit", "Resources", "Localizable.xcstrings"):
            catalog(kit_keys, missing),
        os.path.join(ROOT, "Shared", "InfoPlist.xcstrings"): {
            "sourceLanguage": "en",
            "strings": {
                key: {"localizations": {"en": unit(en), "ru": unit(ru), "uk": unit(uk)}}
                for key, (en, ru, uk) in INFO_PLIST.items()
            },
            "version": "1.0",
        },
    }
    for path, content in outputs.items():
        with open(path, "w", encoding="utf-8") as handle:
            json.dump(content, handle, ensure_ascii=False, indent=2, sort_keys=True)
            handle.write("\n")
    print(f"app/widget keys: {len(app_keys)}, kit keys: {len(kit_keys)}")
    if missing:
        print("Missing translations:")
        for key in sorted(missing):
            print("  ", repr(key))
        sys.exit(1)


if __name__ == "__main__":
    main()
