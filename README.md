# Flight Price Bot — VPS Deployment

Репозиторий для первичной подготовки Ubuntu VPS под приложение Flight Price Bot.
Docker-образ и CI/CD workflow находятся в отдельном app-репозитории; этот репозиторий
только настраивает сервер.

## Требования

- Ubuntu 22.04/24.04 VPS (поддерживается также Debian);
- доступ root или sudo;
- публичный SSH-ключ для пользователя деплоя;
- токены `TELEGRAM_BOT_TOKEN` и `AVIASALES_API_TOKEN`;
- доступ к настройкам GitHub app-репозитория.

## Быстрый старт

Клонируй репозиторий на VPS и запусти скрипт под root, передав публичный SSH-ключ:

```bash
git clone <URL_ЭТОГО_РЕПОЗИТОРИЯ>
cd flight-price-bot-deploy
sudo bash setup-vps.sh "ssh-ed25519 AAAA... flight-price-bot-deploy"
```

Альтернативно ключ можно передать через переменную окружения:

```bash
DEPLOY_PUBKEY="ssh-ed25519 AAAA... flight-price-bot-deploy" sudo -E bash setup-vps.sh
```

Параметры скрипта можно переопределить переменными окружения:

```bash
DEPLOY_USER=deploy \
APP_DIR=/opt/flight-price-bot \
DATA_UID=1000 \
SSH_PORT=22 \
sudo -E bash setup-vps.sh "ssh-ed25519 AAAA... flight-price-bot-deploy"
```

Если SSH-порт отличается от 22, обязательно передай `SSH_PORT`, чтобы firewall
разрешил вход по нужному порту.

Скрипт идемпотентен: повторный запуск не создаёт дубликаты пользователя,
SSH-ключа и каталогов.

## Проверка после скрипта

```bash
id deploy
docker --version
docker compose version
sudo -u deploy docker ps
ls -ld /opt/flight-price-bot /opt/flight-price-bot/data
```

Ожидается:

- пользователь `deploy` существует;
- Docker и Compose plugin установлены;
- `sudo -u deploy docker ps` выполняется без ошибки доступа;
- `/opt/flight-price-bot` принадлежит `deploy:deploy`;
- `/opt/flight-price-bot/data` принадлежит uid `1000`.

## Как заходить на VPS после выполнения скрипта

После выполнения скрипта парольный SSH-вход отключён, а вход возможен только
по ключу. Тот же публичный ключ добавлен пользователям `deploy` и `root`.

Вход как `deploy` (для работы с Docker и деплоя):

```bash
ssh -i ~/.ssh/flight_price_bot_deploy deploy@<VPS_HOST>
```

Вход как `root` (только по ключу):

```bash
ssh -i ~/.ssh/flight_price_bot_deploy root@<VPS_HOST>
```

Если SSH-порт не `22`:

```bash
ssh -i ~/.ssh/flight_price_bot_deploy -p <PORT> deploy@<VPS_HOST>
ssh -i ~/.ssh/flight_price_bot_deploy -p <PORT> root@<VPS_HOST>
```

Важно:

- после скрипта действуют `PasswordAuthentication no` и
  `PermitRootLogin prohibit-password` — вход по паролю больше не работает;
- **не закрывай текущую SSH-сессию**, пока не проверишь вход по ключу в новом
  окне терминала;
- используемый ключ должен совпадать с тем, который передавался в
  `setup-vps.sh`;
- если доступ по ключу не сработал, открой консоль VPS у провайдера, удали
  `/etc/ssh/sshd_config.d/00-flight-price-bot-hardening.conf` и выполни
  `systemctl reload ssh`.

## Заполнение `.env` на VPS

При первом запуске скрипт создаёт `/opt/flight-price-bot/.env` с пустыми полями:

```env
TELEGRAM_BOT_TOKEN=
AVIASALES_API_TOKEN=
```

с владельцем `deploy:deploy` и правами `600`. При повторном запуске существующий
`.env` не перезаписывается.

Впиши значения токенов вручную:

```bash
sudo -u deploy nano /opt/flight-price-bot/.env
```

Проверь, что обе переменные заполнены (сами значения в вывод не попадут):

```bash
sudo grep -E '^(TELEGRAM_BOT_TOKEN|AVIASALES_API_TOKEN)=.+' /opt/flight-price-bot/.env
```

В контейнере путь к БД задаётся через `docker-compose.yml`:
`DB_PATH=/data/flight_prices.db`. Это значение перекрывает `DB_PATH` из `.env`,
поэтому отдельно указывать его в `.env` не обязательно.

## GitHub Secrets в app-репозитории

В app-репозитории открой Settings → Secrets and variables → Actions и добавь:

| Secret | Значение |
| --- | --- |
| `VPS_HOST` | IP или домен VPS |
| `VPS_PORT` | SSH-порт (обычно `22`) |
| `VPS_USER` | `deploy` |
| `VPS_SSH_KEY` | приватный SSH-ключ деплоя целиком |
| `VPS_KNOWN_HOSTS` | вывод `ssh-keyscan` для VPS |

Где взять ключ и `known_hosts`:

```bash
# на локальной машине
ssh-keygen -t ed25519 -C "flight-price-bot-deploy" -f ~/.ssh/flight_price_bot_deploy
cat ~/.ssh/flight_price_bot_deploy.pub   # добавить на VPS (шаг setup-vps.sh)
cat ~/.ssh/flight_price_bot_deploy       # содержимое для VPS_SSH_KEY

ssh-keyscan -p 22 <VPS_HOST>             # содержимое для VPS_KNOWN_HOSTS
```

Для нестандартного SSH-порта укажи `-p <PORT>`.

## Первый деплой

Сделай push в `main` app-репозитория или запусти workflow `CI/CD` вручную
(GitHub Actions → Run workflow). Workflow выполняет `ruff`, `mypy`, `pytest`,
затем собирает Docker-образ и публикует его в GHCR:

```text
ghcr.io/demosheereegochi/flight-price-bot-app:latest
ghcr.io/demosheereegochi/flight-price-bot-app:<commit-sha>
```

После этого на VPS синхронизируется только `docker-compose.yml`, выполняется
`docker compose pull bot` и контейнер пересоздаётся с новым образом.

Проверка на VPS:

```bash
cd /opt/flight-price-bot
docker compose ps
docker compose logs --tail=100 bot
ls -la data
```

Ожидается:

- контейнер `bot` в статусе running/Up;
- в логах нет ошибок токенов/конфигурации;
- в `/opt/flight-price-bot/data/` появился файл `flight_prices.db`.

## Проверка Slice 1 вручную через Telegram

После успешного деплоя открой бота в Telegram и отправь:

```text
/start
/set_route MOW LED 2027-01-15 2027-01-22
/check
```

Ожидается:

- `/start` — приветствие со списком `/set_route` и `/check`;
- `/set_route` — подтверждение сохранения маршрута `MOW → LED` с датами;
- `/check` — числовая цена в рублях или сообщение «Нет данных…»;
- `/check` без предварительного `/set_route` — сообщение «Сначала задайте маршрут…».

## Мониторинг

После `setup-vps.sh` (до или после первого деплоя приложения) установи
monitoring-стек:

```bash
cd flight-price-bot-deploy
sudo bash install-monitoring.sh
```

Скрипт:
- создаёт Docker-сеть `monitoring`, если её нет;
- копирует конфигурацию `monitoring/` в `/opt/monitoring`;
- создаёт `/opt/monitoring/.env` со случайным паролем Grafana (права `600`),
  если файла ещё нет; существующий `.env` не перезаписывает;
- запускает Prometheus, Grafana, Loki, Alloy, cAdvisor и node-exporter.

Повторный запуск обновляет конфиги и дашборды, сохраняя `.env` и volumes с
данными.

### Вход в Grafana

1. На локальной машине открой SSH-туннель:

```powershell
ssh -i "$HOME\.ssh\flight_price_bot_deploy" -o IdentitiesOnly=yes -N -L 3000:127.0.0.1:3000 deploy@<VPS_HOST>
```

Если SSH-порт не `22`, добавь `-p <PORT>`.

2. Открой в браузере `http://127.0.0.1:3000`.

3. Логин и пароль администратора посмотри на VPS:

```bash
sudo cat /opt/monitoring/.env
```

Используй значения `GF_SECURITY_ADMIN_USER` и `GF_SECURITY_ADMIN_PASSWORD`.

### Что показывает дашборд

Дашборд `Flight Price Bot` содержит:
- статус `/metrics` бота и время с последнего `/check`;
- CPU и память контейнера бота;
- CPU, память и свободное место на VPS;
- количество команд `/start`, `/set_route`, `/check`;
- исходы `/check` (`price`, `no_data`, `api_error`, `no_watch`);
- p95 latency `/check`;
- запросы и retry к Aviasales;
- логи бота и отдельную панель error-логов из Loki.

Retention: метрики — 7 дней, логи — 48 часов.

### Обслуживание

```bash
cd /opt/monitoring
docker compose ps
docker compose logs --tail=100 grafana
docker compose up -d
```

Обновление стека: `git pull` в deploy-репозитории и повторный
`sudo bash install-monitoring.sh`.

App-репозиторий на VPS не клонируется: CI собирает образ в GHCR и
синхронизирует только `docker-compose.yml`.

## Безопасность

- не коммить `.env` и приватные ключи в репозитории;
- держи права на `.env` равными `600`;
- в этом репозитории не должно быть токенов и SSH-ключей;
- скрипт отключает парольный SSH-вход и оставляет только вход по ключу;
- входящие порты для бота не открываются: он работает через long polling.
