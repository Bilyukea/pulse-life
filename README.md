# Pulse Life

Личное приложение для iPhone и Apple Watch: питание (КБЖУ), вода, кофе, тело, тренировки, покупки.
Разработка идёт по этапам из ТЗ; сборка полностью в облаке (Codemagic), установка через TestFlight.

- `App/` — приложение iPhone (SwiftUI)
- `Shared/` — модели SwiftData и общий код
- `Widgets/` — виджеты iPhone
- `WatchApp/` — приложение часов
- `App/Services/OmronSecureLink.swift` — прямое сопряжение с тонометром Omron M2+ Connect (HEM-7188T1);
  протокол перенесён из eigger/hass-omron (MIT)
- `App/Services/OBDLink.swift`, `CarTripService.swift`, `App/Features/Car/` — журнал пробегов:
  адаптер OBD2 (ELM327, Bluetooth LE), автозапись поездки в фоне, GPS-трек, оценка расхода
- `project.yml` — описание проекта для XcodeGen (`.xcodeproj` в git не хранится)
- `codemagic.yaml` — сборки: `check` (компиляция), `testflight`

Идентификаторы: `pl.bilyukea.pulselife`, `.widgets`, `.watchkitapp`;
App Group `group.pl.bilyukea.pulselife`; iCloud `iCloud.pl.bilyukea.pulselife`.
