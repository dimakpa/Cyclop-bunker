<div align="center">
  <img src="docs/screenshots/icon.png" width="92" height="92" alt="Значок Cyclop">
  <h1>Cyclop Bunker</h1>
  <p>Панель для macOS, которая раскрывается из чёлки MacBook.<br>Сеть, процессы, напоминания и повседневные инструменты рядом с курсором.</p>
  <p><a href="https://github.com/dimakpa/Cyclop-bunker/raw/refs/heads/downloads/Cyclop-Bunker-macOS-arm64.zip">Скачать</a> · <a href="#сборка-из-исходников">Собрать из исходников</a> · <a href="README.en.md">English</a></p>
</div>

![Панель сети Cyclop Bunker с внешним IP, маршрутом через Clash и Happ, состоянием прокси и историей проверок](docs/screenshots/network.png)

## Что добавили в эту версию

| Вкладка | Возможности |
| --- | --- |
| **Сеть** | Внешний IPv4 и страна, маршрут подключения, переключатель Clash TUN и экспериментальный режим «Бункер» |
| **Мониторинг** | График загрузки CPU, память и давление памяти, процессы и их группы, сортировка по CPU и памяти, завершение процесса с подтверждением |
| **Напоминания** | Apple Reminders в панели. Можно создавать и редактировать задачи, отмечать их выполненными и переключаться между «Сегодня», «Завтра» и «Все» |
| **Буфер и скриншоты** | История буфера, сохранение скриншотов на полке, обнаружение повторных изображений и обработка изображений вне основного потока |

## Clash, Happ и «Бункер»

**«Прокси для Mac»** переключает TUN в Clash Verge Rev. Нужен запущенный сервис Clash с локальным контроллером Mihomo и настроенный прокси. [Скачать Clash Verge Rev](https://github.com/clash-verge-rev/clash-verge-rev/releases)

**Для «Бункера» обязательны Clash Verge Rev, подключённый Happ и свой HTTP-прокси.** Clash отправляет соединения к HTTP-прокси через локальный SOCKS5-порт Happ. Сайты видят внешний адрес прокси. «Бункер» добавляет правила системного фильтра PF для этого маршрута. Amnezia и другие VPN-клиенты автоматически вместо Happ не подключаются. [Скачать Happ](https://github.com/Happ-proxy/happ-desktop/releases/)

### Настройка «Бункера»

1. Создайте `~/Library/Application Support/Cyclop/bunker.json` по примеру ниже. Замените демонстрационные IPv4-адреса своими. `proxyIPv4` — адрес HTTP-прокси, а `expectedPublicIPv4` — адрес, который должен видеть сайт. В `happEndpoints` укажите IP, порт и протокол серверов, к которым подключается Happ. В `happLocalPorts` укажите дополнительные локальные порты Happ.
2. В Clash добавьте SOCKS5-узел `Happ-Local` на `127.0.0.1:10808` и HTTP-узел `Bunker-Exit` с `dialer-proxy: Happ-Local`. Оставьте пароль прокси в профиле Clash. Укажите `mode: rule`, `allow-lan: false`, `mixed-port: 7897` и правила `NETWORK,udp,REJECT` и `MATCH,Bunker-Exit` в этом порядке. Для DNS используйте `https://1.1.1.1/dns-query#Bunker-Exit` в `dns.nameserver` и перехват DNS в TUN.
3. Подключите Happ. Во вкладке «Сеть» Cyclop включите «Прокси для Mac», затем «Бункер» и подтвердите запрос macOS. Если PF уже занят другим приложением или Cyclop не может определить нужный маршрут, включение остановится.

```json
{
  "proxyName": "Bunker-Exit",
  "proxyIPv4": "198.51.100.20",
  "proxyPort": 3128,
  "expectedPublicIPv4": "198.51.100.20",
  "clashPort": 7897,
  "happSocksPort": 10808,
  "happLocalPorts": [10801, 10809],
  "happEndpoints": [
    { "transport": "tcp", "address": "203.0.113.10", "port": 443 }
  ]
}
```

Этот режим экспериментальный. PF остаётся активным после закрытия Cyclop. Чтобы вернуться к обычной сети, выключите «Бункер» в Cyclop. Если приложение недоступно, перезагрузите Mac. Проверка внешнего IP периодическая и зависит от того, какой адрес использует сам прокси для выхода. [Как работают проверки и PF](SECURITY.md#сеть)

## Скриншоты

Демонстрационные данные в интерфейсе Cyclop. Адреса, встречи и процессы созданы для примера.

| Мониторинг | Напоминания |
| --- | --- |
| ![График CPU, память и список процессов](docs/screenshots/monitor.png) | ![Список задач в Apple Reminders](docs/screenshots/reminders.png) |

<details>
<summary>Остальные инструменты</summary>

| Музыка | Полка файлов |
| --- | --- |
| ![Управление воспроизведением](docs/screenshots/media.png) | ![Временная полка для файлов и скриншотов](docs/screenshots/shelf.png) |

| Буфер обмена | Заготовки |
| --- | --- |
| ![История буфера обмена](docs/screenshots/clipboard.png) | ![Тексты для повторного использования](docs/screenshots/snippets.png) |

| Календарь | Перевод |
| --- | --- |
| ![Ближайшая встреча и кнопка подключения](docs/screenshots/calendar.png) | ![Две колонки перевода с английского на русский](docs/screenshots/translate.png) |

| Валюта | Утилиты |
| --- | --- |
| ![Конвертер валют](docs/screenshots/currency.png) | ![Блокировка клавиатуры для чистки](docs/screenshots/utilities.png) |

| Телесуфлёр | Настройки |
| --- | --- |
| ![Сценарий рядом с камерой](docs/screenshots/teleprompter.png) | ![Настройки видимых вкладок и поведения панели](docs/screenshots/settings.png) |

</details>

## Установка

Нужны **macOS 15 или новее** и Swift 6 для сборки. Панель работает и на Mac без чёлки. Чтобы открыть её, наведите курсор на верхнюю часть экрана по центру или нажмите значок Cyclop в строке меню.

Готовая сборка для Apple Silicon доступна в [ZIP-архиве](https://github.com/dimakpa/Cyclop-bunker/raw/refs/heads/downloads/Cyclop-Bunker-macOS-arm64.zip). Распакуйте архив и перенесите `Cyclop.app` в «Программы». Сборка подписана ad-hoc, поэтому при первом запуске macOS может потребовать подтверждение в «Конфиденциальность и безопасность». Идентификатор приложения совпадает с исходным Cyclop. Если он уже установлен, сохраните его копию перед заменой. [Контрольная сумма SHA-256](https://github.com/dimakpa/Cyclop-bunker/raw/refs/heads/downloads/SHA256SUMS.txt).

### Сборка из исходников

```bash
git clone https://github.com/dimakpa/Cyclop-bunker.git
cd Cyclop-bunker
./Scripts/bundle.sh
open build/Cyclop.app
```

[Безопасность и разрешения](SECURITY.md) · [Архитектура исходного Cyclop](docs/architecture.md)

## Происхождение проекта

Мы взяли [Cyclop от akalikbergenov](https://github.com/akalikbergenov/cyclop) за основу и доработали под свои задачи. Публикуем нашу версию, чтобы её могли использовать и развивать другие. Авторство и история оригинала сохранены. [Лицензия MIT](LICENSE).
