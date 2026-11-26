# Деплой сервера Милиончика на VPS с нуля

Инструкция ведёт от покупки VPS до работающего `https://<домен>/api/v1/health`, ежедневных бэкапов и обновлений. На сервере работают три контейнера из `deploy/docker-compose.yml`: `db` (PostgreSQL 18.6), `server` (сервер Милиончика, собирается из `server/Dockerfile`) и `caddy` (HTTPS-сертификат Let's Encrypt и проксирование `/api/*`, `/privacy`, `/consent`, `/delete-account`). Наружу открыты только порты 80 и 443 Caddy, база и сервер доступны только внутри сети Docker.

Обозначения:

- `<домен>` - имя сервера, например `api.example.ru` (домен ещё не выбран).
- `<IP-сервера>` - публичный IPv4-адрес VPS из панели провайдера.
- Блоки `bash` выполняются на сервере (Ubuntu), блоки `powershell` - на своём компьютере с Windows.
- Пользователь на сервере - `deploy`, код - в `/opt/milionchik`. Если выбираешь другие, замени их во всех командах (и в строке crontab).

Как проверялась инструкция (25.10.2026): шаги 9-15 (`.env`, запуск, health, бэкап, проверка и оба варианта восстановления, пересборка при обновлении, логи, отчёты об ошибках) и часть таблицы шага 16 (пустой `.env`, сменённый пароль базы, короткий `JWT_SECRET`, остановленные `server` и `db`) прогнаны на Windows 11 + Docker Desktop 29.8 с `DOMAIN=localhost` - Caddy выдаёт сертификат своего локального центра, поэтому там `curl -k`. Не проверялись: шаги 1-8 (VPS, SSH, swap, sysctl, ufw, установка Docker, DNS, клонирование) - VPS ещё нет; строка crontab, `journalctl`, `scp`, `git pull` и `docker image prune` - нужен настоящий сервер.

## 1. Выбор VPS

| Что | Рекомендация | Откуда цифры |
|---|---|---|
| Система | Ubuntu Server 26.04 LTS (64-бит) | Актуальная LTS: вышла в апреле 2026, стандартная поддержка до мая 2031 ([ubuntu.com/about/release-cycle](https://ubuntu.com/about/release-cycle), проверено 25.10.2026). Docker официально поддерживает 26.04, 24.04 и 22.04 LTS - если у провайдера ещё нет 26.04, подойдёт 24.04 |
| Архитектура и виртуализация | x86_64 (amd64), KVM | Образы и сборка проверялись только на amd64. В контейнерных VPS (OpenVZ, LXC) Docker и `sysctl` часто недоступны |
| Память | 2 ГБ; минимум 1 ГБ + swap 2 ГБ (шаг 3) | Лимиты контейнеров в compose: db 512 МБ + server 256 МБ + caddy 128 МБ = 896 МБ (это потолки, а не резерв). Замер 25.10.2026 на тестовых данных: в покое db 26 МБ, server 15 МБ, caddy 13 МБ; 26.10.2026 под нагрузкой 200 одновременных регистраций и входов (argon2id не больше 4 сразу) пик server 160 МБ; сборка сервера (`dart compile exe` на 1 CPU) - пик около 350 МБ. Ubuntu Server: минимум 1 ГБ для облачных образов, советуют от 3 ГБ ([системные требования](https://ubuntu.com/server/docs/reference/installation/system-requirements/), страница написана для 24.04) |
| Процессор | 1 vCPU | Сборка сервера на 1 CPU локально - 9 с, на VPS дольше (не замерялось) |
| Диск | SSD от 20 ГБ | Ubuntu - до 5 ГБ (советуют от 25 ГБ на всё). Образы: postgres:18.6 650 МБ + caddy:2.11.7 93 МБ + сервер 24 МБ (около 770 МБ), для сборки сервера ещё dart:3.13.6 1,2 ГБ и кэш сборки. Логи контейнеров - до 50 МБ на контейнер (ротация в compose). База и 14 ежедневных бэкапов - по объёму данных |
| Сеть | Публичный IPv4 | DNS - только A-запись (шаг 7) |

На Windows понадобится клиент OpenSSH - в Windows 11 он встроен:

```powershell
ssh -V
```

Ответ вида `OpenSSH_for_Windows_9.5p2, LibreSSL 3.8.2`.

## 2. Первичная настройка Ubuntu

### 2.1. SSH-ключ на Windows

```powershell
ssh-keygen -t ed25519 -C "milionchik-vps"
Get-Content $env:USERPROFILE\.ssh\id_ed25519.pub
```

`ssh-keygen` спросит путь (Enter - `C:\Users\<имя>\.ssh\id_ed25519`) и пароль ключа (лучше задать). Если ключ уже есть и спрашивает `Overwrite (y/n)?` - ответить `n` и взять существующий. Закрытый ключ `id_ed25519` никому не передавать.

Строку `ssh-ed25519 AAAA… milionchik-vps` (открытый ключ) вставить в поле «SSH-ключ» при заказе VPS. Если провайдер выдал только пароль root, положить ключ на сервер так (спросит пароль root один раз):

```powershell
Get-Content $env:USERPROFILE\.ssh\id_ed25519.pub | ssh root@<IP-сервера> "umask 077; mkdir -p ~/.ssh && tr -d '\r' >> ~/.ssh/authorized_keys"
```

`tr -d '\r'` убирает символ конца строки Windows, который PowerShell добавляет при передаче текста в `ssh`.

### 2.2. Вход и обновления

```powershell
ssh root@<IP-сервера>
```

При первом входе `ssh` покажет отпечаток ключа сервера - если провайдер показывает его в панели, сверить и ответить `yes`. Если провайдер создал пользователя `ubuntu` вместо root - войти им и выполнить `sudo -i`.

```bash
apt update && apt full-upgrade -y
[ -f /var/run/reboot-required ] && reboot
```

Если сервер ушёл в перезагрузку - подождать минуту и войти снова.

Часовой пояс по умолчанию - UTC, его можно не менять: сервер Милиончика пишет логи в UTC, а время запуска бэкапа в crontab (шаг 12) задаётся по поясу сервера. Посмотреть: `timedatectl`.

### 2.3. Пользователь без root

```bash
adduser deploy
usermod -aG sudo deploy
install -d -m 700 -o deploy -g deploy /home/deploy/.ssh
install -m 600 -o deploy -g deploy /root/.ssh/authorized_keys /home/deploy/.ssh/authorized_keys
```

`adduser` спросит пароль (он нужен для `sudo`, сохранить в менеджер паролей), а потом имя и другие данные - их можно пропустить через Enter. Если входили пользователем `ubuntu`, во второй команде `install` вместо `/root/.ssh/authorized_keys` - `/home/ubuntu/.ssh/authorized_keys`.

Не закрывая текущее окно, в новом окне PowerShell:

```powershell
ssh deploy@<IP-сервера>
```

и на сервере:

```bash
sudo -v && echo sudo ok
```

Дальше всё делается от `deploy`.

### 2.4. SSH только по ключу, без root

```bash
sudo tee /etc/ssh/sshd_config.d/10-milionchik.conf >/dev/null <<'EOF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
EOF
sudo sshd -t
sudo systemctl restart ssh.service
sudo sshd -T | grep -E '^(permitrootlogin|passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication) '
```

Должно вывести `permitrootlogin no`, `passwordauthentication no`, `kbdinteractiveauthentication no`, `pubkeyauthentication yes`. Имя файла начинается с `10-`: OpenSSH берёт первое встреченное значение, а файлы из `sshd_config.d` читаются по алфавиту, поэтому настройки должны идти раньше файла облачного образа `50-cloud-init.conf`, который может включать вход по паролю ([Ubuntu: OpenSSH server](https://ubuntu.com/server/docs/how-to/security/openssh-server/)).

Проверить в новом окне PowerShell, пока старое открыто: `ssh deploy@<IP-сервера>` входит, `ssh root@<IP-сервера>` отвечает `Permission denied (publickey)`.

### 2.5. Автоматические обновления

В Ubuntu Server пакет `unattended-upgrades` стоит и включён сразу: раз в день он ставит обновления безопасности Ubuntu ([Ubuntu: automatic updates](https://ubuntu.com/server/docs/how-to/software/automatic-updates/)). Проверить:

```bash
cat /etc/apt/apt.conf.d/20auto-upgrades
ls /var/log/unattended-upgrades/
```

В первом файле должна быть строка `APT::Periodic::Unattended-Upgrade "1";`. Сам он не перезагружает сервер и не обновляет пакеты Docker (они из репозитория Docker, а не Ubuntu) - это делается вручную раз в месяц (шаг 13.3).

## 3. Swap (если памяти меньше 2 ГБ)

```bash
free -h
swapon --show
```

Если `swapon --show` ничего не вывел и памяти 1 ГБ:

```bash
sudo fallocate -l 2G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
free -h
```

В строке `Swap:` должно стать `2.0Gi`.

## 4. Буфер UDP для HTTP/3

Caddy отвечает и по HTTP/3 (UDP 443) и просит у ядра буфер UDP 7 МБ. Без настройки в логе Caddy появляется строка `failed to sufficiently increase receive buffer size (was: 208 kiB, wanted: 7168 kiB, got: 416 kiB)` - HTTP/3 работает, но медленнее. Значения - из [quic-go: UDP Buffer Sizes](https://github.com/quic-go/quic-go/wiki/UDP-Buffer-Sizes):

```bash
sudo tee /etc/sysctl.d/60-milionchik-udp.conf >/dev/null <<'EOF'
net.core.rmem_max=7500000
net.core.wmem_max=7500000
EOF
sudo sysctl --system
sysctl net.core.rmem_max net.core.wmem_max
```

Должно вывести `net.core.rmem_max = 7500000` и `net.core.wmem_max = 7500000`; после перезагрузки значения сохраняются. Если провайдер запрещает менять эти параметры (`sysctl --system` пишет ошибку про `net.core.rmem_max`), шаг можно пропустить. Если Caddy уже запущен - `docker compose restart caddy` (из `/opt/milionchik/deploy`).

## 5. Файрвол ufw

```bash
sudo apt install -y ufw
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw allow 443/udp
sudo ufw enable
sudo ufw status verbose
```

На вопрос `Command may disrupt existing ssh connections. Proceed with operation (y|n)?` ответить `y` - порт 22 уже открыт. В выводе `Status: active`, `Default: deny (incoming)` и правила для 22/tcp, 80/tcp, 443/tcp, 443/udp (IPv4 и `(v6)`). 80 нужен Let's Encrypt для проверки домена и для перенаправления на HTTPS, 443/udp - HTTP/3.

Важно: порты, которые публикует Docker (`ports:` в compose), обходят правила ufw ([Docker: Docker and ufw](https://docs.docker.com/engine/network/packet-filtering-firewalls/)). В `docker-compose.yml` опубликованы только 80 и 443 Caddy; не добавляй `ports:` сервисам `db` и `server` - они окажутся открыты в интернет независимо от ufw.

Если у провайдера есть свой файрвол в панели - открыть там те же порты.

## 6. Docker

Официальный способ - apt-репозиторий Docker: [docs.docker.com/engine/install/ubuntu](https://docs.docker.com/engine/install/ubuntu/) (проверено 25.10.2026, страница обновлена 12.10.2026; в репозитории для 26.04 на эту дату docker-ce 29.9.2 и docker-compose-plugin 5.6.1). Команды ниже - из этой страницы; если она изменилась, делать по ней.

Убрать пакеты, которые конфликтуют с Docker (на чистой системе apt скажет, что их нет):

```bash
sudo apt remove $(dpkg --get-selections docker.io docker-compose docker-compose-v2 docker-doc docker-buildx podman-docker containerd runc | cut -f1)
```

Подключить репозиторий:

```bash
sudo apt update
sudo apt install ca-certificates curl
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
sudo tee /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF
sudo apt update
```

Установить и проверить:

```bash
sudo apt install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo docker run --rm hello-world
systemctl is-enabled docker
```

`hello-world` печатает `Hello from Docker!`, `is-enabled` - `enabled` (Docker сам стартует после перезагрузки).

Запуск `docker` без `sudo` ([post-installation steps](https://docs.docker.com/engine/install/linux-postinstall/)):

```bash
sudo usermod -aG docker $USER
exit
```

Войти снова (`ssh deploy@<IP-сервера>`) и проверить:

```bash
docker version --format '{{.Server.Version}}'
docker compose version
```

Группа `docker` даёт права, равные root, - в неё добавляется только `deploy`.

Логи контейнеров отдельно настраивать не нужно: ротация (`json-file`, 10 МБ × 5 файлов на контейнер) задана в `docker-compose.yml`.

## 7. DNS

У регистратора домена создать A-запись: имя `<домен>` → значение `<IP-сервера>`, TTL 300-3600. `DOMAIN` в `.env` (шаг 9) должен совпадать с этим именем буква в букву.

AAAA-запись (IPv6) не создавать, а если регистратор поставил свою (например, на страницу-заглушку) - удалить. Сети Docker в `docker-compose.yml` только IPv4: подключения по IPv6 Docker передаёт в контейнер через свой прокси ([Docker: port publishing](https://docs.docker.com/engine/network/port-publishing/)), и Caddy видит не адрес телефона, а адрес внутри Docker (предполагаю по устройству прокси Docker, не проверялось). Тогда лимиты сервера по IP (30 запросов в минуту на `/auth/*`) делили бы все клиенты IPv6 на одних. Включение IPv6 - отдельная правка compose.

Проверить с Windows (может занять до TTL после изменения записи):

```powershell
Resolve-DnsName <домен> -Type A -DnsOnly
Resolve-DnsName <домен> -Type AAAA -DnsOnly
```

Первая команда должна вернуть `<IP-сервера>`, вторая - не вернуть ни одной строки с типом `AAAA`. На сервере: `getent hosts <домен>`.

Запускать Caddy (шаг 10) только после того, как A-запись отвечает правильным адресом: сертификат он запрашивает сразу при старте.

## 8. Код на сервер

На сервер попадает то, что лежит в ветке `main` на GitHub, - перед деплоем изменения должны быть запушены.

```bash
sudo apt install -y git
sudo install -d -o deploy -g deploy /opt/milionchik
git clone https://github.com/MASHINKA34/tracer-deneg.git /opt/milionchik
cd /opt/milionchik
git log -1 --oneline
ls -l deploy/backup.sh deploy/restore.sh
```

Последняя команда должна показать `-rwxr-xr-x` (скрипты исполняемые).

## 9. Настройки `.env`

`deploy/.env` в git не попадает. Пароли генерируются прямо в файл и на экран не выводятся:

```bash
cd /opt/milionchik/deploy
cp .env.example .env
chmod 600 .env
sed -i "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=$(openssl rand -hex 32)|" .env
sed -i "s|^JWT_SECRET=.*|JWT_SECRET=$(openssl rand -base64 48)|" .env
sed -i "s|^INVITE_CODE_SECRET=.*|INVITE_CODE_SECRET=$(openssl rand -base64 48)|" .env
sed -i "s|^LOG_LEVEL=.*|LOG_LEVEL=info|" .env
sed -i "s|^DOMAIN=.*|DOMAIN=<домен>|" .env
nano .env
```

В `nano` заполнить настройки страницы `https://<домен>/privacy` (политика обработки персональных данных) - они видны всем: `PRIVACY_OPERATOR` (оператор персональных данных), `PRIVACY_CONTACT` (отдельная почта или Telegram для вопросов о данных), `PRIVACY_STORAGE_LOCATION` (страна и город, где стоят база и бэкапы) и при необходимости `PRIVACY_LOGS_RETENTION`, `PRIVACY_BACKUP_RETENTION`, `PRIVACY_TRANSPORT` (таблица ниже). Каждое значение - до 300 символов, длиннее - сервер не стартует и называет переменную. Кавычки не нужны, пробелы и кириллица допустимы, символ `$` - нет. Страница сама место базы не называет и пишет то, что вписано, поэтому вписывать только правду. Сохранить: Ctrl+O, Enter, выход - Ctrl+X.

| Переменная | Что это |
|---|---|
| `DOMAIN` | Имя из шага 7 |
| `POSTGRES_PASSWORD` | Пароль базы, 64 символа `0-9a-f` (входит в адрес подключения сервера, поэтому только латиница и цифры) |
| `JWT_SECRET` | Секрет подписи токенов, 64 символа |
| `INVITE_CODE_SECRET` | Секрет хешей кодов приглашения (HMAC-SHA256), 64 символа. Смена отменяет все действующие коды приглашения |
| `LOG_LEVEL` | `info`; `debug` - только на время разбора (шаг 14) |
| `PRIVACY_CONTACT`, `PRIVACY_OPERATOR` | Для `/privacy` и `/consent` (контакт - и для `/delete-account`); пустые - на странице «не указан» и `WARN` в логе сервера |
| `PRIVACY_STORAGE_LOCATION` | Где стоят база и бэкапы, для `/privacy`; пусто - «не указано» и `WARN` |
| `PRIVACY_LOGS_RETENTION` | Сколько живут журналы с IP-адресами; пусто - «до переполнения журнала (50 МБ)» (ротация Docker 10 МБ × 5, шаг 14) и `WARN`. Если перед сервером nginx или другой прокси со своим журналом, вписать срок его ротации |
| `PRIVACY_BACKUP_RETENTION` | Сколько хранится бэкап; пусто - «14 дней» (`KEEP_DAYS` в `backup.sh`) и `WARN`. Копии вне сервера (12.3) - удалять в тот же срок или вписать их срок |
| `PRIVACY_TRANSPORT` | Как телефон связан с сервером; пусто - «напрямую с сервером оператора по HTTPS» и `WARN`. Через туннель или чужой прокси - назвать его |

Проверить, что всё заполнено, не показывая значения:

```bash
awk -F= '/^[A-Z_]+=/ { print $1 " " length(substr($0, index($0, "=") + 1)) }' .env
docker compose config --quiet && echo config ok
```

Первая команда печатает длины: `POSTGRES_PASSWORD 64`, `JWT_SECRET 64`, `INVITE_CODE_SECRET 64`, у остальных - больше 0. Вторая - `config ok`; если переменной нет, например `required variable DOMAIN is missing a value: DOMAIN is required, set it in deploy/.env`. `docker compose config` без `--quiet` печатает пароли - не запускать при посторонних и не вставлять его вывод в чаты.

- Команды с `openssl` выполнять один раз, до первого запуска. PostgreSQL запоминает пароль при создании тома с данными; если потом поменять `POSTGRES_PASSWORD`, сервер не стартует (шаг 16).
- Сразу сохранить копию `.env` в менеджер паролей: с ней сервер переносится на новый VPS (шаг 12.5). Показать файл, чтобы скопировать: `cat .env`.

## 10. Запуск

```bash
cd /opt/milionchik/deploy
docker compose up -d --build --wait
docker compose ps
```

Первый запуск скачивает образы (около 770 МБ и 1,2 ГБ образ сборки) и собирает сервер - несколько минут. Локально при скачанных образах сборка заняла 17 с, запуск до healthy - 10 с. `--wait` ждёт, пока все три контейнера станут healthy; при ошибке пишет `dependency failed to start: container milionchik-server-1 is unhealthy` - смотреть шаг 16.

В `docker compose ps` у `milionchik-db-1`, `milionchik-server-1`, `milionchik-caddy-1` статус `Up … (healthy)`, порты есть только у caddy: `0.0.0.0:80->80/tcp`, `0.0.0.0:443->443/tcp`, `0.0.0.0:443->443/udp` (и то же для `[::]`).

При старте сервер сам применяет миграции базы под блокировкой - отдельной команды нет.

## 11. Проверка

На сервере:

```bash
curl -fsS https://<домен>/api/v1/health
curl -sSI http://<домен>/api/v1/health | head -2
docker compose logs caddy | grep -E 'certificate obtained|could not get certificate'
```

С Windows:

```powershell
curl.exe -sS https://<домен>/api/v1/health
curl.exe -sSI https://<домен>/api/v1/health
```

Ожидается:

- health - `{"status":"ok","version":"0.1.0","db":"ok"}` (версия - текущая версия сервера);
- `http://` - `HTTP/1.1 308 Permanent Redirect` и `Location: https://<домен>/api/v1/health`;
- в заголовках HTTPS-ответа `Strict-Transport-Security: max-age=31536000`, `X-Content-Type-Options: nosniff`, `X-Request-Id: …`, заголовка `Server` нет;
- в логе Caddy `certificate obtained successfully {"identifier": "<домен>", …}` (на VPS издатель - Let's Encrypt; локально проверялось только с `"issuer": "local"`);
- в браузере открываются `https://<домен>/privacy`, `https://<домен>/consent` (согласие на обработку персональных данных) и `https://<домен>/delete-account`, любой другой путь - 404 (`/admin` - тоже, пока не настроена админ-панель, раздел «Админ-панель» в конце);
- в логе сервера (`docker compose logs server | grep -E 'privacy page|PRIVACY_'`) строка `INFO  [server] privacy page version=1 date=26.11.2026 operator=set contact=set storage=set logsRetention=… backupRetention=… transport=…` без самих значений; `WARN  [server] PRIVACY_… is empty → …` - эта настройка пустая, на странице «не указан», «не указано» или значение по умолчанию (шаг 9). Версия и дата текста политики меняются только с кодом (`privacyVersion`, `privacyDate` в `server/lib/web/privacy_page.dart`). Рядом строка `INFO  [server] consent page path=/consent version=1 date=26.11.2026 operator=set contact=set`; версия согласия - `consentVersion` в `shared/lib/src/consent/consent.dart`, дата - `consentDate` в `server/lib/web/consent_page.dart`. После смены `consentVersion` (сервер и новая сборка приложения) приложение заново показывает экран согласия всем, кто принимал старую версию.

## 12. Бэкапы и восстановление

Скрипты `deploy/backup.sh` и `deploy/restore.sh` работают с контейнером `db` через `docker compose`, настройки берут из `deploy/.env`. Справка: `./backup.sh --help`, `./restore.sh --help`.

### 12.1. Бэкап вручную

```bash
/opt/milionchik/deploy/backup.sh
ls -lh /opt/milionchik/deploy/backups/
```

Файл `deploy/backups/milionchik-ГГГГ-ММ-ДД_ЧЧММСС.dump` (формат `pg_dump` custom, проверяется `pg_restore --list` до переименования из `.partial`). Хранятся 14 дней: старше удаляются после удачного нового бэкапа. Последняя строка вывода:

```
2026-10-25T20:58:25.165+03:00 INFO  [backup] backup finished file=…/deploy/backups/milionchik-2026-10-25_205823.dump size_bytes=35583 dump_ms=620 deleted_old=0 in 3416ms run=20261025205821-22637
```

Ошибка - строка `ERROR [backup] … step=<шаг>` с причиной и код выхода 1, например `database container is not running service=db (start it: docker compose up -d db)`.

### 12.2. Каждый день по расписанию

```bash
crontab -e
```

(при первом запуске выбрать редактор, проще всего `nano`) и добавить строку:

```
30 3 * * * /opt/milionchik/deploy/backup.sh 2>&1 | logger -t milionchik-backup
```

Бэкап каждый день в 03:30 по времени сервера (UTC по умолчанию - это 06:30 по Москве). Проверить: `crontab -l`. На следующий день:

```bash
sudo journalctl -t milionchik-backup --since yesterday
ls -lh /opt/milionchik/deploy/backups/
```

### 12.3. Копия бэкапов вне сервера

Бэкапы на том же VPS пропадут вместе с ним - раз в неделю копировать их к себе (PowerShell):

```powershell
New-Item -ItemType Directory -Force D:\Backups\milionchik
scp "deploy@<IP-сервера>:/opt/milionchik/deploy/backups/milionchik-*.dump" D:\Backups\milionchik\
```

В бэкапе все данные пользователей (логины, траты, комментарии, хэши паролей) - хранить в закрытой папке, не в общих облачных папках. Страница `/privacy` обещает срок бэкапов из `PRIVACY_BACKUP_RETENTION` (пусто - 14 дней) и место из `PRIVACY_STORAGE_LOCATION`: копии старше срока удалять и здесь или вписать их настоящий срок и место.

### 12.4. Проверка бэкапа

Раз в месяц и после настройки - восстановить последний бэкап во временную базу и сравнить число строк с рабочей:

```bash
cd /opt/milionchik/deploy
./restore.sh --check "$(ls -t backups/milionchik-*.dump | head -1)"
```

Рабочая база не меняется, временная удаляется. Итог (время в начале строк опущено):

```
INFO  [backup] restored rows db=restore_check_… users=2 budgets=2 budget_members=2 categories=22 expenses=6 recurring_rules=0 schema_migrations=3 in 626ms
INFO  [backup] restore check matches live database tables=7 differ=0
```

`restore check differs from live database … differ=N` - нормально, если после бэкапа данные менялись.

### 12.5. Восстановление

На том же сервере (откат данных к бэкапу):

```bash
cd /opt/milionchik/deploy
./backup.sh
docker compose stop server
./restore.sh --replace backups/milionchik-<дата>.dump milionchik
docker compose start server
curl -fsS https://<домен>/api/v1/health
```

Первая команда - бэкап текущего состояния на случай, если откат понадобится отменить. Бэкап восстанавливается во временную базу и только потом заменяет `milionchik`; при ошибке рабочая база остаётся как была. Если не остановить сервер, скрипт откажется: `database has active connections, stop the server first (docker compose stop server)`.

На новом сервере (старый VPS потерян): шаги 1-9, но в шаге 9 вместо генерации паролей вставить сохранённый `.env`; затем без шага 10:

```powershell
ssh deploy@<IP-сервера> "mkdir -p /opt/milionchik/deploy/backups"
scp D:\Backups\milionchik\milionchik-<дата>.dump deploy@<IP-сервера>:/opt/milionchik/deploy/backups/
```

```bash
cd /opt/milionchik/deploy
docker compose up -d --wait db
./restore.sh --replace backups/milionchik-<дата>.dump milionchik
docker compose up -d --build --wait
curl -fsS https://<домен>/api/v1/health
```

Сервер видит, что миграции уже применены: `migrations: nothing to apply, 3 already applied`. Затем - шаг 11 и расписание бэкапов (12.2).

**Телефоны после восстановления.** Всё, что попало на сервер после момента бэкапа, на сервере пропадает. Телефоны, которые синхронизировались позже бэкапа, помнят позицию синхронизации впереди сервера и не получат часть новых изменений (так устроен pull по курсору; на телефоне не проверялось). После восстановления каждому пользователю - «Профиль» → «Выйти» и войти снова: выход стирает данные и позицию синхронизации на телефоне, вход скачивает всё с сервера заново. Траты, которые остались только на телефоне, при этом пропадут.

## 13. Обновление

### 13.1. Новая версия кода

```bash
cd /opt/milionchik/deploy
./backup.sh
docker compose logs --no-color server > ~/server-$(date +%F-%H%M).log
git pull --ff-only
docker compose up -d --build --wait
docker compose ps
curl -fsS https://<домен>/api/v1/health
docker image prune -f
```

- Перед обновлением - бэкап (откат данных - шаг 12.5) и копия логов сервера: при пересоздании контейнера его старые логи удаляются.
- Миграция `0011_erase_deleted_icons_and_budget_names.sql` необратима: стирает фото у удалённых категорий и заменяет название удалённых бюджетов на «Удалённый бюджет». Вернуть их можно только из бэкапа, снятого до обновления. В логе сервера строка `cleaned category icons=N, budget names=N`.
- `up -d --build` пересобирает сервер и пересоздаёт только изменившиеся контейнеры (локально - 16 с: `milionchik-server-1 Recreated`, у `db` и `caddy` - `Running`). Перерыв в работе API - несколько секунд. Новые миграции сервер применит сам; в health - новая версия.
- `docker image prune -f` удаляет старые образы сервера без имени.
- `git pull --ff-only` отказывается, если на сервере правили файлы репозитория: `git status` покажет какие. `.env` и `backups/` git не трогает.

Откат кода: `git log --oneline -5`, `git checkout <хэш>`, `docker compose up -d --build --wait`. Если новая версия успела применить миграцию, старый сервер стартует с предупреждением `migrations: … is applied but missing … (database is newer than this server?)` - если он работает неправильно, восстановить бэкап, сделанный перед обновлением. Вернуться на ветку: `git checkout main`.

### 13.2. Версии образов

Версии закреплены: `postgres:18.6`, `caddy:2.11.7` в `deploy/docker-compose.yml`, `dart:3.13.6` и `busybox:1.38.0-musl` в `server/Dockerfile`. Само на сервере ничего не обновляется: новую версию образа ставит разработчик правкой этих файлов в репозитории, на сервер она приходит обычным обновлением (13.1), нужные образы `up` скачивает сам.

- PostgreSQL внутри 18 (18.6 → 18.7) - просто новый тег: минорные версии не требуют выгрузки и загрузки данных ([postgresql.org/support/versioning](https://www.postgresql.org/support/versioning/)).
- Мажорная версия (19 и дальше) заменой тега не делается: данные 18 лежат в томе в `/var/lib/postgresql/18/docker`, и новая версия, скорее всего, создала бы рядом пустую базу. Это отдельная задача с переносом данных через бэкап и `restore.sh`.

### 13.3. Ubuntu и Docker

Раз в месяц:

```bash
sudo apt update && sudo apt full-upgrade -y
[ -f /var/run/reboot-required ] && sudo reboot
```

Обновление пакетов Docker перезапускает Docker, а с ним и контейнеры. После перезагрузки контейнеры поднимаются сами (`restart: unless-stopped`), проверить: `cd /opt/milionchik/deploy && docker compose ps` и health.

## 14. Логи

Все команды - из `/opt/milionchik/deploy`.

```bash
docker compose logs -f --tail 100 server
docker compose logs --since 1h server | grep -E ' (ERROR|WARN) '
docker compose logs server | grep rid=<rid>
docker compose logs --since 1h caddy
docker compose logs --since 1h db
sudo journalctl -t milionchik-backup --since today
sudo journalctl -u docker --since today
```

`-f` - следить в реальном времени (выход - Ctrl+C). Строка сервера:

```
2026-10-25T17:58:16.245+00:00 INFO  [http] POST /api/v1/sync/push 200 in 13ms size=156 ip=172.30.80.4 rid=f5c29ffc124e8adb
```

Время UTC с миллисекундами, уровень, модуль, сообщение, `key=value`. Все строки одного запроса связаны `rid` (заголовок ответа `X-Request-Id`). В `ip=` access-лога - адрес Caddy внутри сети Docker (`172.30.80.x`), а не телефона. Паролей, токенов и кодов в логах нет: секреты видны как `***`, логины как `an***`.

Ротация: у каждого контейнера до 5 файлов по 10 МБ, старые строки удаляются. Логи контейнера пропадают при его пересоздании (обновление, правка `.env`) - нужное сохранить заранее: `docker compose logs --no-color server > ~/server-$(date +%F-%H%M).log`.

Подробные логи на время разбора:

```bash
sed -i "s|^LOG_LEVEL=.*|LOG_LEVEL=debug|" .env
docker compose up -d --wait server
```

В логе - `INFO  [server] log level debug` и строки `DEBUG`. После разбора вернуть `LOG_LEVEL=info` той же парой команд.

## 15. Отчёты об ошибках из приложения

Приложение отправляет падения, ошибки и «Отправить логи разработчику» на `POST /api/v1/client-errors`. Сервер хранит их 30 дней (уборка раз в сутки) и пишет в свой лог строку без текста ошибки. Отчёты и обращения, отправленные со входом, удаляются сразу вместе с аккаунтом; отправленные без входа хранятся до конца срока:

```bash
cd /opt/milionchik/deploy
docker compose logs --since 24h server | grep 'client error received'
```

```
2026-10-25T17:58:16.733+00:00 WARN  [client-errors] client error received id=511df2dd-0714-4f74-8ad3-39de5bd02923 kind=error appVersion=1.0.0+4001 androidSdk=36 userId=none auth=none size=204 messageBytes=37 messageHash=e0ab5c42324b stackBytes=35 logsBytes=0 in 4ms rid=9a783620d81b784a
```

Отчёты целиком видны в админ-панели, раздел «Падения» (раздел «Админ-панель» в конце). Список отчётов в консоли - `server/bin/admin.dart errors`. В образе сервера Dart нет, поэтому команда запускается во временном контейнере Dart: первый раз скачать зависимости (нужен интернет), потом запуск в сети `milionchik_backend`, где доступна база. Из `/opt/milionchik`:

```bash
cd /opt/milionchik
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/src/server/.dart_tool/pub-cache -v "$PWD":/src -w /src/server dart:3.13.6 dart pub get --enforce-lockfile
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/src/server/.dart_tool/pub-cache --network milionchik_backend --env-file deploy/.env -v "$PWD":/src -w /src/server dart:3.13.6 sh -c 'DATABASE_URL="postgres://milionchik:${POSTGRES_PASSWORD}@db:5432/milionchik?sslmode=disable" exec dart run bin/admin.dart errors --since 1d'
```

Первую команду повторять только после обновления кода (13.1). Пароль базы берётся из `deploy/.env` внутри контейнера и в командной строке не виден. Вместо `--since 1d` - `30m`, `12h`, `7d`; `--limit N` - сколько показать (1-1000, по умолчанию 50). Вывод:

```
client errors since 2026-10-24 17:59:34 +00:00 (1d): 1 found, showing 1, newest first
received             id                                    kind   app         sdk  device    user  stack  logs  message
-------------------  ------------------------------------  -----  ----------  ---  --------  ----  -----  ----  -------------------------------------
2026-10-25 17:58:16  511df2dd-0714-4f74-8ad3-39de5bd02923  error  1.0.0+4001  36   r82-test  -     35 B   -     r82 test report: StateError bad state
```

Один отчёт целиком (стек и приложенные логи) - по `id`:

```bash
cd /opt/milionchik/deploy
docker compose exec db psql -U milionchik -d milionchik -x -c "SELECT received_at, kind, app_version, android_sdk, device_model, message, stack, logs FROM client_errors WHERE id = '<id>'"
```

## 16. Если что-то сломалось

Сначала - из `/opt/milionchik/deploy`:

```bash
docker compose ps
docker compose logs --since 15m server | grep -E ' (ERROR|WARN) '
df -h /
free -h
```

| Что видно | Причина и что делать |
|---|---|
| `required variable POSTGRES_PASSWORD is missing a value: POSTGRES_PASSWORD is required, set it in deploy/.env` | Не заполнен `deploy/.env` или команда запущена не из `/opt/milionchik/deploy` - шаг 9 |
| `dependency failed to start: container milionchik-server-1 is unhealthy` | Сервер не стартует - причина в `docker compose logs server`, строки ниже |
| `ERROR [db] Postgres connect failed db:5432 (attempt 5/5) … 28P01: password authentication failed for user "milionchik"` | `POSTGRES_PASSWORD` в `.env` поменяли после первого запуска. Вернуть прежнее значение из менеджера паролей и `docker compose up -d --wait`. Если прежнего нет - задать базе новый: `docker compose exec db psql -U milionchik -d milionchik`, в нём `\password milionchik` (ввести значение из `.env`), `\q`, затем `docker compose up -d --wait` (этот путь не проверялся) |
| `ERROR [server] config invalid: JWT_SECRET is too short (8 chars), need ≥ 32` | Исправить значение в `.env` (шаг 9) и `docker compose up -d --wait` |
| `ERROR [server] config invalid: INVITE_CODE_SECRET is required (random string, ≥ 32 chars)` или `… is too short` | В `.env` нет `INVITE_CODE_SECRET` или он короче 32 символов: строка `sed` для него из шага 9 и `docker compose up -d --wait` |
| `migration failed … rolled back` в логе сервера | Ошибка новой миграции: в строке файл и SQLSTATE. Каждая миграция идёт в своей транзакции, упавшая откатилась целиком. Не перезапускать по кругу: откатить код (13.1) и сообщить разработчику |
| health отвечает `502`, в логе Caddy, например, `dial tcp: lookup server: i/o timeout` | Контейнер `server` остановлен или перезапускается: `docker compose ps`, логи сервера, `docker compose up -d --wait` |
| health отвечает `503` и `{"status":"degraded",…,"db":"error"}`, в логе `WARN  [health] database check failed` | База недоступна: `docker compose ps db`, `docker compose logs --since 15m db`, место на диске `df -h /`; запуск - `docker compose up -d --wait db` |
| Браузер или `curl` ругается на сертификат, в логе Caddy `could not get certificate` | A-запись не указывает на сервер (шаг 7), закрыты 80/443 (ufw и файрвол провайдера, шаг 5) или `DOMAIN` не совпадает с именем. Caddy сам повторяет попытки с паузами, а при неудаче с Let's Encrypt пробует ZeroSSL ([Caddy: automatic HTTPS](https://caddyserver.com/docs/automatic-https)); не перезапускать его по кругу - у Let's Encrypt лимит 5 неудачных проверок домена в час ([rate limits](https://letsencrypt.org/docs/rate-limits/)). После исправления - `docker compose restart caddy` |
| Контейнер перезапускается по кругу, `docker inspect --format '{{.State.OOMKilled}} {{.RestartCount}}' milionchik-server-1` показывает `true` | Не хватает памяти: `sudo journalctl -k \| grep -i oom`; добавить swap (шаг 3) или память VPS |
| Кончилось место (`No space left on device`) | `docker system df` и `du -sh backups/`. Освободить: `docker image prune -f` (старые образы), `docker builder prune -f` (кэш сборки, следующая сборка будет дольше) |
| При скачивании образов `toomanyrequests` | Лимит Docker Hub на анонимные загрузки: подождать час или войти `docker login` |
| В логе Caddy `failed to sufficiently increase receive buffer size` | Не сделан шаг 4 |
| Бэкап не появился | `sudo journalctl -t milionchik-backup --since yesterday`: строка `ERROR [backup] … step=<шаг>` с причиной; `crontab -l` - есть ли строка |
| Приложение показывает «Не задан адрес сервера» | APK собран без `API_URL` - раздел ниже |

После перезагрузки VPS контейнеры поднимаются сами; если нет - `sudo systemctl status docker` и `docker compose up -d --wait`.

## 17. Удаление аккаунта по запросу

Если человек не помнит пароль и потерял код восстановления, он пишет на `PRIVACY_CONTACT` из `deploy/.env`: страницы `/delete-account` и `/privacy` обещают удалить аккаунт вручную в течение 30 дней и предупреждают, что могут быть вопросы об аккаунте. Как проверить, что пишет владелец, решает оператор. Удаление - командой `admin.dart delete-account` во временном контейнере Dart, как в разделе 15 (зависимости скачивает первая команда оттуда). Сначала без `--yes` - команда только показывает, что будет удалено, и ничего не меняет. Из `/opt/milionchik`:

```bash
cd /opt/milionchik
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/src/server/.dart_tool/pub-cache --network milionchik_backend --env-file deploy/.env -v "$PWD":/src -w /src/server dart:3.13.6 sh -c 'DATABASE_URL="postgres://milionchik:${POSTGRES_PASSWORD}@db:5432/milionchik?sslmode=disable" exec dart run bin/admin.dart delete-account <логин>'
```

```
account olga userId=<id>: nothing deleted yet, run again with --yes to delete
  personal budget <id>: erased with 2 expenses, 1 recurring, 11 categories
  shared budget <id>: owner, 1 other member → ownership passes to the earliest member, own expenses stay: 1
  shared budget <id>: owner, no other members → erased with 1 expense
  sessions: 1 → deleted
  profile: name, birthday, password and recovery code erased; login released, it can be registered again
```

Удаление - та же команда с `--yes` после логина (`delete-account <логин> --yes`). Правила те же, что при удалении в приложении:

```
account olga userId=<id> deleted: budgetsDeleted=2 (personal=1 shared=1) budgetsTransferred=1 budgetsLeft=0 sharedExpensesKept=1 invitesRevoked=0 sessionsDeleted=1
```

Вместе с аккаунтом в той же транзакции удаляются его отчёты об ошибках, обращения с картинками и сохранённые ответы синхронизации (`push_batches`); в логе сервера строка `account delete removed client_errors=N feedback=N push_batches=N`. Общий бюджет без других участников удаляется с названием «Удалённый бюджет». Обращение, которое телефон отправил после конца сессии, приходит без автора и к аккаунту не привязано - оно удаляется по общему сроку.

Код выхода 1 и строка `no account with login <логин>` или `account <логин> is already deleted` - такого аккаунта нет или он уже удалён, ничего не удалено. Отменить удаление нельзя, вернуть данные можно только из бэкапа (12.5) вместе со всей базой.

## Приложение для этого сервера

Release-сборка на Windows - корневой [README.md](../README.md), разделы «Подпись release-сборки» и «Release-сборка». Адрес сервера задаётся при сборке:

```powershell
cd app
flutter build apk --release --dart-define=API_URL=https://<домен>/api/v1
```

Готовый файл - `app\build\app\outputs\flutter-apk\app-release.apk`, один на все телефоны; в GitHub Releases он загружается под именем `milionchik.apk`. Без `--split-per-abi`: у раздельных APK versionCode другой (`2002` вместо `2`), и плашка обновления у них не появится.

Перед раздачей APK проверить с Windows, что `curl.exe -sS https://<домен>/api/v1/health` отвечает `"status":"ok"`.

## Версия приложения

Сервер сообщает приложению, какая версия последняя и какая минимальная: `GET /api/v1/app/version` без авторизации, ответ кэшируется 10 минут (`Cache-Control: max-age=600`). Приложение проверяет при каждом запуске и при возврате на экран, если с прошлой проверки прошло больше 6 часов, показывает плашку «Вышла версия …» над карточкой месяца, а если его сборка ниже минимальной - экран «Обнови, чтобы продолжить». Каждый запрос приложения несёт `X-App-Version` (versionCode) и `X-App-Version-Name`, в логе сервера они видны полем `app=2/1.1.0`; старые сборки без заголовка считаются сборкой 1.

| Переменная | Что это |
|---|---|
| `APP_LATEST_VERSION_CODE` | versionCode последнего APK - число после `+` в `version` из `app/pubspec.yaml` (у `1.1.0+2` это `2`). Пусто - проверка выключена: плашки нет, при старте `WARN app version check disabled: APP_LATEST_VERSION_CODE is empty` |
| `APP_LATEST_VERSION_NAME` | Имя этой версии, как `1.1.0`; обязательно, если задан код |
| `APP_DOWNLOAD_URL` | Ссылка на APK, обязательна, если задан код. Для GitHub Releases - `https://github.com/MASHINKA34/tracer-deneg/releases/latest/download/milionchik.apk` (всегда последний релиз) |
| `APP_MIN_VERSION_CODE` | Минимальная сборка, пусто - 1. Сборки ниже получают `426 upgrade_required` на `/api/v1/sync/*` и `/api/v1/me` и экран обязательного обновления |
| `APP_RELEASE_NOTES` | Что нового, до 500 символов, необязательно; первая строка видна на плашке. Кириллица и пробелы без кавычек допустимы, `$` - нет |

Неверное значение (не число, нет имени или ссылки при заданном коде, заметки длиннее 500 символов) - сервер не стартует и пишет `config invalid: …` с названием переменной.

`deploy/docker-compose.yml` передаёт серверу только перечисленные в нём переменные, `APP_*` среди них нет. Один раз добавить в `environment` сервиса `server` (в `docker-compose.yml` или в свой override-файл compose) пять строк:

```yaml
      APP_LATEST_VERSION_CODE: ${APP_LATEST_VERSION_CODE:-}
      APP_LATEST_VERSION_NAME: ${APP_LATEST_VERSION_NAME:-}
      APP_MIN_VERSION_CODE: ${APP_MIN_VERSION_CODE:-}
      APP_DOWNLOAD_URL: ${APP_DOWNLOAD_URL:-}
      APP_RELEASE_NOTES: ${APP_RELEASE_NOTES:-}
```

Порядок выпуска новой версии: сначала сервер (обновление 13.1, новые миграции применятся сами), потом APK в GitHub Releases, потом в `deploy/.env` новые `APP_LATEST_*` и перезапуск сервера:

```bash
cd /opt/milionchik/deploy
nano .env
docker compose up -d --wait server
docker compose logs --no-color server | grep 'app version'
curl -fsS https://<домен>/api/v1/app/version
```

В логе - `INFO  [app] app version config latest=2/1.1.0 min=1 url=github.com …`, в ответе - новые `latestVersionCode` и `latestVersionName`. `APP_MIN_VERSION_CODE` поднимать, только когда новый APK уже опубликован: иначе приложение покажет экран обновления, а скачать будет нечего.

## Админ-панель

`https://<домен>/admin` - страницы того же сервера для создателя приложения: «Обращения» (что люди прислали кнопкой «Отправить логи разработчику»: текст, скриншоты, журнал; заметка для себя, закрыть, удалить, скачать журнал) и «Падения» (отчёты `client_errors` целиком, старые «Отправить логи» из версий до 1.1 - с пометкой). Вход - отдельный пароль админа и 6 цифр из приложения-аутентификатора (TOTP), аккаунты Милиончика тут не участвуют. Без настроек `/admin` отвечает 404, как любой неизвестный путь.

### Настройка (один раз)

1. Поставить на телефон приложение-аутентификатор с TOTP: Aegis, 2FAS, Google Authenticator или другое.
2. Сгенерировать значения командой `admin.dart setup`. Она спросит пароль админа два раза (ввод скрыт, не короче 12 символов; лучше латиница, цифры и знаки - консоль может передать кириллицу не в той кодировке, что браузер), ничего не сохраняет и базу не трогает; каждый запуск даёт новые секреты. На своём компьютере, из корня репозитория:

   ```powershell
   cd server
   dart run bin/admin.dart setup
   ```

   Или на сервере во временном контейнере Dart, как в разделе 15 (зависимости скачивает первая команда оттуда); `-it` нужен, чтобы ввод пароля был скрыт (этот путь не проверялся):

   ```bash
   cd /opt/milionchik
   docker run --rm -it -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/src/server/.dart_tool/pub-cache -v "$PWD":/src -w /src/server dart:3.13.6 dart run bin/admin.dart setup
   ```

   Вывод (значения свои при каждом запуске):

   ```
   ADMIN_PASSWORD_HASH='$argon2id$v=19$m=19456,t=2,p=1$…$…'
   ADMIN_TOTP_SECRET=…
   ADMIN_SESSION_SECRET=…

   Authenticator app (Aegis, Google Authenticator, 2FAS…): add an account
   by this otpauth link, or by hand - key …, time-based,
   SHA-1, 6 digits, 30 seconds:
   otpauth://totp/Milionchik:admin?secret=…&issuer=Milionchik&algorithm=SHA1&digits=6&period=30
   ```

3. В аутентификаторе добавить аккаунт вручную: ключ - значение `ADMIN_TOTP_SECRET`, тип - по времени, SHA-1, 6 цифр, 30 секунд (или открыть ссылку `otpauth://` на телефоне, если приложение это умеет). Ссылку и ключ не вставлять в онлайн-генераторы QR-кодов: это секрет второго фактора.
4. Три строки `ADMIN_*` вставить в `deploy/.env` как есть. Хеш - обязательно в одинарных кавычках: в нём есть `$`, без кавычек docker compose подставит вместо `$…` пустые переменные, и сервер не стартует (`config invalid: ADMIN_PASSWORD_HASH must be an argon2id hash …`). Пароль админа и копию `.env` сохранить в менеджер паролей.
5. Перезапустить сервер и Caddy (в `Caddyfile` к серверу пропускаются `/admin` и `/admin/*`, `docker-compose.yml` передаёт серверу три `ADMIN_*`):

   ```bash
   cd /opt/milionchik/deploy
   docker compose up -d --wait
   docker compose restart caddy
   docker compose logs --no-color server | grep '\[admin\] admin '
   ```

   В логе строка `INFO  [admin] admin ready path=/admin passwordHash=argon2id(m=19456,t=2,p=1) totp=sha1/6digits/30s window=±1 totpSecret=***(32) sessionSecret=***(64) cookie=__Host-admin secure=true session=12h loginLimits=5/15m/ip,20/60m/global sessionsEnded=0`. Если хоть одна переменная пустая - `INFO  [admin] admin disabled: ADMIN_TOTP_SECRET empty → /admin answers 404, sessionsEnded=0` (в строке - какие пустые).
6. Открыть `https://<домен>/admin` с компьютера или телефона, ввести пароль и код из аутентификатора.

| Переменная | Что это |
|---|---|
| `ADMIN_PASSWORD_HASH` | Argon2id-хеш пароля админа, те же параметры, что у паролей пользователей |
| `ADMIN_TOTP_SECRET` | Секрет TOTP в base32 (RFC 6238: SHA-1, 30 секунд, 6 цифр; принимается код соседнего 30-секундного шага) |
| `ADMIN_SESSION_SECRET` | Не короче 32 символов: ключ HMAC для id сессий и токенов форм |
| `ADMIN_COOKIE_SECURE` | Только для разработки без HTTPS (ниже); на сервере не задавать |

Неверное значение (хеш не argon2id, секрет не base32 или короче 16 байт, секрет сессий короче 32 символов) - сервер не стартует и пишет `config invalid: …` с названием переменной. Смена любого `ADMIN_*` и перезапуск завершают все сессии админа (в строке `admin ready` - `sessionsEnded=N`). Выключить админку - очистить любую из трёх переменных и перезапустить сервер.

### Как устроен вход

- Пароль и код проверяются вместе, ответ на любую ошибку один - «Неверный пароль или код». Уже использованный код второй раз не принимается (и после «Выйти», и после перезапуска сервера).
- 5 неудач с одного IP за 15 минут или 20 неудач со всех IP за час - дальше «Слишком много попыток» (HTTP 429 с `Retry-After`), пока окно не освободится; пароль и код в это время не проверяются. Счётчики в памяти сервера, перезапуск их обнуляет.
- Сессия - 12 часов с момента входа, cookie `__Host-admin` (HttpOnly, Secure, SameSite=Strict). «Выйти» в шапке завершает эту сессию, «Выйти везде» внизу страницы - все.
- Все формы - только POST с токеном сессии и проверкой Origin (браузер на этих страницах присылает `Origin: null` из-за `Referrer-Policy: no-referrer`, тогда принимается `Sec-Fetch-Site: same-origin`). Иначе - 403 «Форма устарела».
- Страницы не индексируются (`X-Robots-Tag: noindex, nofollow`), не кэшируются (`Cache-Control: no-store`), без скриптов и внешних ресурсов (CSP `default-src 'none'`). Скриншоты и журнал отдаются только со входом; без cookie - переход на страницу входа без содержимого.
- TOTP зависит от часов: на сервере `timedatectl` должен показывать `System clock synchronized: yes`, на телефоне - время по сети.
- Время на страницах - в часовом поясе сервера: при +03:00 подпись «МСК», иначе `UTC±чч:мм` (контейнер без переменной `TZ` обычно живёт в UTC - подпись будет `UTC+00:00`; не проверялось).

Журнал действий админа - таблица `admin_log` (вход, неудача входа, выход, «выйти везде», просмотр обращения и отчёта, заметка, закрытие, возврат в новые, удаление, скачивание журнала; без текстов), хранится 180 дней, уборка - раз в сутки вместе с остальными (`admin-log-cleanup`). Посмотреть последние записи:

```bash
cd /opt/milionchik/deploy
docker compose exec db psql -U milionchik -d milionchik -c "SELECT at, action, object_id, ip, outcome FROM admin_log ORDER BY id DESC LIMIT 20"
```

### Логи

```bash
cd /opt/milionchik/deploy
docker compose logs --since 24h server | grep '\[admin\]'
```

```
INFO  [admin] admin login ok ip=203.0.113.5 session=e933e87bed6b codeOffset=-1 expiresAt=2026-11-26T14:13:34.473+03:00 in 110ms rid=9efda6823ae651c8
WARN  [admin] admin login failed ip=203.0.113.5 reason=bad_credentials check=password failures=1/5 global=1/20 in 111ms rid=af236d3aab965ca8
WARN  [admin] admin login failed ip=203.0.113.5 reason=locked limiter=admin-login-ip failures=5/5 retryAfter=900s → 429, password and code not checked rid=ee67474f421b2ede
INFO  [admin] admin action=close id=630d92ec-c62c-498d-a165-a25f43514079 in 3ms rid=…
```

`check=` говорит, что не совпало: `password`, `code`, `both` или `code_reused`. Пароля, кода, cookie, секретов, текстов обращений, заметок и журналов в логах нет.

| Что видно | Что делать |
|---|---|
| `/admin` отвечает 404 | В логе `admin disabled: … empty` - заполнить переменные (шаг 4) и перезапустить. Если `admin ready` есть, а 404 от Caddy - не перезапущен Caddy после обновления `Caddyfile` |
| Всегда «Неверный пароль или код», в логе `check=code` | Уехали часы сервера или телефона, либо в аутентификаторе другой ключ. `codeOffset=-1` или `1` у удачных входов - часы расходятся на полминуты |
| `check=code` с чужого IP | Пароль верный, не совпал только код: пароль утёк. Сразу `admin setup` заново и заменить все три значения |
| «Форма устарела» (403), в логе `origin check failed` или `csrf token` | Открыть страницу заново (форма из старой сессии или с другого сайта) |
| «Слишком много попыток» (429) | Подождать время из `Retry-After` (до 15 минут для своего IP, до часа, если сработал общий лимит) |

### Разработка без HTTPS

Cookie `__Host-admin` требует HTTPS. Чтобы войти на своём компьютере по `http://127.0.0.1:<PORT>/admin`, в `server/.env` к трём `ADMIN_*` добавить `ADMIN_COOKIE_SECURE=false` при `HOST=127.0.0.1`: cookie называется `admin` и идёт без Secure, Origin `http://` принимается. С `ADMIN_COOKIE_SECURE=false` и другим `HOST` сервер не стартует.
