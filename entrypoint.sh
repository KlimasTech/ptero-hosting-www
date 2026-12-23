#!/bin/bash
# Hosting www: nginx + PHP-FPM (8.2-8.5) + MariaDB + Redis w jednym kontenerze Pterodactyla, jeden port HTTP.
# Dziala jako uid 988, root FS tylko do odczytu: wszystko w /home/container.
set -u

ROOT=/home/container
cd "$ROOT" || exit 1
export HOME="$ROOT"

SITE=$ROOT/www           # katalog strony (tu wgrywasz pliki)
RUN=$ROOT/run
ETC=$ROOT/etc
LOG=$ROOT/logs
DATA=$ROOT/mysql
RDATA=$ROOT/redis
TMP=$ROOT/tmp
SECRETS=$ROOT/.hosting-secrets
CREDS=$ROOT/CREDENTIALS.txt
BACKUPS=$ROOT/backups

PORT="${SERVER_PORT:-8080}"
PUBLIC_HOST="${PUBLIC_HOST:-localhost}"
SITE_URL="${SITE_URL:-http://$PUBLIC_HOST:$PORT}"; SITE_URL="${SITE_URL%/}"
PHP_VERSION="${PHP_VERSION:-8.5}"
DOCROOT="${DOCROOT:-}"                  # podkatalog www, np. public (Laravel/Symfony)
DB_ENABLED="${DB_ENABLED:-1}"
REDIS_ENABLED="${REDIS_ENABLED:-0}"
PMA_ENABLED="${PMA_ENABLED:-1}"
UPLOAD_LIMIT="${UPLOAD_LIMIT:-64M}"
PHP_MEMORY_LIMIT="${PHP_MEMORY_LIMIT:-256M}"
PHP_MAX_CHILDREN="${PHP_MAX_CHILDREN:-6}"
INNODB_BUFFER="${INNODB_BUFFER:-64M}"
REDIS_MAXMEMORY="${REDIS_MAXMEMORY:-64mb}"
TZ="${TZ:-Europe/Warsaw}"; export TZ

log() { echo "[WWW] $*"; }
rand() { head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "${1:-24}"; }

case "$PHP_VERSION" in 8.2|8.3|8.4|8.5) ;; *) log "UWAGA: nieznana wersja PHP '$PHP_VERSION', uzywam 8.5"; PHP_VERSION=8.5;; esac
FPM_BIN="/usr/sbin/php-fpm$PHP_VERSION"; PHP_BIN="/usr/bin/php$PHP_VERSION"
[ -x "$FPM_BIN" ] && [ -x "$PHP_BIN" ] || { log "BLAD: brak PHP $PHP_VERSION w obrazie"; exit 1; }

mkdir -p "$SITE" "$RUN" "$ETC" "$LOG" "$DATA" "$RDATA" "$TMP" "$BACKUPS" "$ROOT/bin" \
         "$TMP/nginx_body" "$TMP/nginx_fcgi" "$TMP/nginx_proxy" "$TMP/nginx_uwsgi" "$TMP/nginx_scgi" "$TMP/pma" "$TMP/sessions"
chmod 700 "$TMP"
export TMPDIR="$TMP" PHPRC="$ETC" COMPOSER_HOME="$ROOT/.composer" COMPOSER_CACHE_DIR="$TMP/composer-cache"
ln -sf "$PHP_BIN" "$ROOT/bin/php"
export PATH="$ROOT/bin:$ROOT/vendor/bin:$SITE/vendor/bin:$PATH"

# ---- sekrety (generowane raz) ----
[ -f "$SECRETS" ] || { umask 077; { echo "DB_PASS=$(rand 28)"; echo "ROOT_PASS=$(rand 28)"; echo "PMA_SECRET=$(rand 32)"; } > "$SECRETS"; }
# shellcheck disable=SC1090
. "$SECRETS"

# ---- konfiguracje ----
cat > "$ETC/mysql.cnf" <<CNF
[client]
socket=$RUN/mysql.sock

[mysqld]
datadir=$DATA
socket=$RUN/mysql.sock
pid-file=$RUN/mysql.pid
tmpdir=$TMP
skip-networking
character-set-server=utf8mb4
collation-server=utf8mb4_unicode_ci
innodb_buffer_pool_size=$INNODB_BUFFER
innodb_log_file_size=32M
max_connections=40
log_error=$LOG/mysql-error.log
CNF

cat > "$ETC/php.ini" <<INI
memory_limit=$PHP_MEMORY_LIMIT
upload_max_filesize=$UPLOAD_LIMIT
post_max_size=$UPLOAD_LIMIT
max_execution_time=120
date.timezone=$TZ
sys_temp_dir=$TMP
upload_tmp_dir=$TMP
session.save_path=$TMP/sessions
mysqli.default_socket=$RUN/mysql.sock
pdo_mysql.default_socket=$RUN/mysql.sock
expose_php=0
display_errors=${PHP_DISPLAY_ERRORS:-Off}
error_log=$LOG/php-error.log
opcache.enable=1
opcache.memory_consumption=96
opcache.max_accelerated_files=10000
opcache.validate_timestamps=1
opcache.revalidate_freq=2
INI

cat > "$ETC/php-fpm.conf" <<CNF
[global]
pid=$RUN/php-fpm.pid
error_log=$LOG/php-fpm.log
daemonize=no

[www]
listen=$RUN/php-fpm.sock
pm=dynamic
pm.max_children=$PHP_MAX_CHILDREN
pm.start_servers=2
pm.min_spare_servers=1
pm.max_spare_servers=3
pm.max_requests=500
clear_env=no
catch_workers_output=yes
CNF

PMA_BLOCK=""
if [ "$PMA_ENABLED" = 1 ] && [ "$DB_ENABLED" = 1 ] && [ -d /opt/phpmyadmin ]; then
  PMA_BLOCK=$(cat <<NGX
    location = /phpmyadmin { return 301 /phpmyadmin/; }
    location ^~ /phpmyadmin/ {
      root /opt;
      index index.php;
      location ~ \.php\$ {
        include /etc/nginx/fastcgi_params;
        fastcgi_pass unix:$RUN/php-fpm.sock;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_param HTTPS \$fwd_https;
        fastcgi_read_timeout 300;
      }
    }
NGX
)
  cat > "$ETC/pma-config.inc.php" <<PHP
<?php
\$cfg['blowfish_secret'] = '$PMA_SECRET';
\$cfg['Servers'][1]['auth_type'] = 'cookie';
\$cfg['Servers'][1]['host'] = 'localhost';
\$cfg['Servers'][1]['AllowNoPassword'] = false;
\$cfg['Servers'][1]['AllowRoot'] = false;
\$cfg['TempDir'] = '$TMP/pma';
\$cfg['VersionCheck'] = false;
\$cfg['SendErrorReports'] = 'never';
\$cfg['ShowServerInfo'] = false;
PHP
fi

WEBROOT="$SITE${DOCROOT:+/$DOCROOT}"
cat > "$ETC/nginx.conf" <<NGINX
worker_processes 2;
pid $RUN/nginx.pid;
error_log $LOG/nginx-error.log warn;

events { worker_connections 1024; }

http {
  include /etc/nginx/mime.types;
  default_type application/octet-stream;
  client_body_temp_path $TMP/nginx_body;
  fastcgi_temp_path $TMP/nginx_fcgi;
  proxy_temp_path $TMP/nginx_proxy;
  uwsgi_temp_path $TMP/nginx_uwsgi;
  scgi_temp_path $TMP/nginx_scgi;

  access_log $LOG/access.log;
  sendfile on;
  keepalive_timeout 65;
  server_tokens off;
  client_max_body_size $UPLOAD_LIMIT;
  gzip on;
  gzip_types text/plain text/css application/json application/javascript text/xml application/xml image/svg+xml;

  set_real_ip_from 127.0.0.1;
  set_real_ip_from 10.0.0.0/8;
  set_real_ip_from 172.16.0.0/12;
  set_real_ip_from 192.168.0.0/16;
  real_ip_header X-Forwarded-For;
  real_ip_recursive on;

  map \$http_x_forwarded_proto \$fwd_https { default off; https on; }

  server {
    listen $PORT default_server;
    listen [::]:$PORT default_server;
    server_name _;
    root $WEBROOT;
    index index.php index.html index.htm;

    location = /favicon.ico { log_not_found off; }
    location ~ /\.(?!well-known) { deny all; }
    location ~* /(?:uploads|files|upload)/.*\.php\$ { deny all; }
    location ~* ^/(?:composer\.(?:json|lock)|package(?:-lock)?\.json|\.env.*)\$ { deny all; }
    location / { try_files \$uri \$uri/ /index.html /index.php?\$args =404; }

$PMA_BLOCK
    location ~ \.php\$ {
      include /etc/nginx/fastcgi_params;
      fastcgi_split_path_info ^(.+\.php)(/.+)\$;
      try_files \$uri =404;
      fastcgi_pass unix:$RUN/php-fpm.sock;
      fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
      fastcgi_param HTTPS \$fwd_https;
      fastcgi_read_timeout 120;
      fastcgi_buffers 16 16k;
      fastcgi_buffer_size 32k;
    }

    location ~* \.(css|js|jpg|jpeg|png|gif|ico|svg|webp|avif|woff2?)\$ {
      expires 7d;
      add_header Cache-Control "public";
      try_files \$uri =404;
    }
  }
}
NGINX

cat > "$ETC/redis.conf" <<CNF
port 0
unixsocket $RUN/redis.sock
unixsocketperm 770
dir $RDATA
pidfile $RUN/redis.pid
logfile $LOG/redis.log
daemonize no
save ""
appendonly no
maxmemory $REDIS_MAXMEMORY
maxmemory-policy allkeys-lru
CNF

MYSQL_ARGS=(--defaults-file="$ETC/mysql.cnf")

# ---- zatrzymanie ----
STOPPED=0
cleanup() {
  [ "$STOPPED" = 1 ] && return
  STOPPED=1
  log "zatrzymywanie uslug..."
  [ -f "$RUN/nginx.pid" ] && kill -QUIT "$(cat "$RUN/nginx.pid")" 2>/dev/null
  [ -f "$RUN/php-fpm.pid" ] && kill -QUIT "$(cat "$RUN/php-fpm.pid")" 2>/dev/null
  if [ "$REDIS_ENABLED" = 1 ] && [ -S "$RUN/redis.sock" ]; then redis-cli -s "$RUN/redis.sock" shutdown nosave 2>/dev/null; fi
  if [ "$DB_ENABLED" = 1 ] && [ -S "$RUN/mysql.sock" ]; then
    mariadb-admin "${MYSQL_ARGS[@]}" -uroot -p"$ROOT_PASS" shutdown 2>/dev/null || mariadb-admin "${MYSQL_ARGS[@]}" -uroot shutdown 2>/dev/null
    for _ in $(seq 1 25); do [ -S "$RUN/mysql.sock" ] || break; sleep 1; done
  fi
  log "zatrzymano."
  exit 0
}
trap cleanup SIGTERM SIGINT

# ---- Redis ----
if [ "$REDIS_ENABLED" = 1 ]; then
  rm -f "$RUN/redis.sock"
  redis-server "$ETC/redis.conf" >> "$LOG/redis-stdout.log" 2>&1 &
  for _ in $(seq 1 20); do [ -S "$RUN/redis.sock" ] && break; sleep 0.5; done
  [ -S "$RUN/redis.sock" ] && log "Redis: gniazdo $RUN/redis.sock" || log "UWAGA: Redis nie wystartowal (logs/redis.log)"
fi

# ---- MariaDB ----
if [ "$DB_ENABLED" = 1 ]; then
  FIRST_DB=0
  if [ ! -d "$DATA/mysql" ]; then
    FIRST_DB=1
    log "inicjalizacja bazy MariaDB..."
    mariadb-install-db "${MYSQL_ARGS[@]}" --datadir="$DATA" --auth-root-authentication-method=normal --skip-test-db >> "$LOG/mysql-install.log" 2>&1 \
      || { log "BLAD: mariadb-install-db (logs/mysql-install.log)"; tail -5 "$LOG/mysql-install.log"; exit 1; }
  fi
  rm -f "$RUN/mysql.sock"
  mariadbd "${MYSQL_ARGS[@]}" >> "$LOG/mysql-stdout.log" 2>&1 &
  for _ in $(seq 1 60); do
    { mariadb-admin "${MYSQL_ARGS[@]}" -uroot ping >/dev/null 2>&1 || mariadb-admin "${MYSQL_ARGS[@]}" -uroot -p"$ROOT_PASS" ping >/dev/null 2>&1; } && break
    sleep 1
  done
  [ -S "$RUN/mysql.sock" ] || { log "BLAD: MariaDB nie wystartowala (logs/mysql-error.log)"; tail -5 "$LOG/mysql-error.log" 2>/dev/null; exit 1; }
  if [ "$FIRST_DB" = 1 ]; then
    mariadb "${MYSQL_ARGS[@]}" -uroot <<SQL
CREATE DATABASE IF NOT EXISTS hosting CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'hosting'@'localhost' IDENTIFIED BY '$DB_PASS';
ALTER USER 'hosting'@'localhost' IDENTIFIED BY '$DB_PASS';
GRANT ALL PRIVILEGES ON \`hosting%\`.* TO 'hosting'@'localhost';
ALTER USER 'root'@'localhost' IDENTIFIED BY '$ROOT_PASS';
FLUSH PRIVILEGES;
SQL
    log "baza 'hosting' i uzytkownik 'hosting' utworzone"
  fi
  log "MariaDB: gniazdo $RUN/mysql.sock (bez portu TCP)"
fi

# ---- strona startowa (tylko gdy katalog pusty; statyczna, wiec Twoj index.php/index.html ja zastapi) ----
if [ -z "$(ls -A "$SITE" 2>/dev/null)" ]; then
  mkdir -p "$WEBROOT"
  cat > "$WEBROOT/index.html" <<HTML
<!doctype html><meta charset="utf-8"><title>Hosting www</title>
<style>body{font:16px system-ui;max-width:42rem;margin:12vh auto;padding:0 1rem;color:#222}code{background:#eee;padding:.1em .3em;border-radius:4px}</style>
<h1>Hosting www działa</h1>
<p>PHP $PHP_VERSION. Wgraj swoje pliki do katalogu <code>www${DOCROOT:+/$DOCROOT}</code> w Menedżerze plików (lub przez SFTP) &mdash; ta strona zniknie, gdy dodasz własny <code>index.html</code> lub <code>index.php</code>.</p>
<p>Dane bazy danych znajdziesz w pliku <code>CREDENTIALS.txt</code>.</p>
HTML
fi

# ---- dane dostepowe ----
(
  umask 077
  {
    echo "Strona:     $SITE_URL"
    echo "PHP:        $PHP_VERSION (zmiana: zmienna PHP_VERSION w zakladce Startup, potem restart)"
    echo "Katalog:    www/ (podkatalog dokumentu glownego: zmienna DOCROOT)"
    if [ "$DB_ENABLED" = 1 ]; then
      echo "Baza:       host=localhost (gniazdo unix, bez portu TCP) nazwa=hosting uzytkownik=hosting haslo=$DB_PASS"
      echo "            uzytkownik 'hosting' moze tworzyc bazy o nazwach zaczynajacych sie od 'hosting'"
      [ "$PMA_ENABLED" = 1 ] && echo "phpMyAdmin: $SITE_URL/phpmyadmin/  (uzytkownik hosting, haslo jak do bazy; root zablokowany)"
    fi
    [ "$REDIS_ENABLED" = 1 ] && echo "Redis:      gniazdo unix $RUN/redis.sock"
  } > "$CREDS"
)

# ---- PHP-FPM + nginx ----
rm -f "$RUN/php-fpm.sock"
"$FPM_BIN" --nodaemonize --fpm-config "$ETC/php-fpm.conf" -c "$ETC/php.ini" >> "$LOG/php-fpm-stdout.log" 2>&1 &
for _ in $(seq 1 20); do [ -S "$RUN/php-fpm.sock" ] && break; sleep 0.5; done
[ -S "$RUN/php-fpm.sock" ] || { log "BLAD: php-fpm nie wystartowal (logs/php-fpm.log)"; tail -5 "$LOG/php-fpm.log" 2>/dev/null; exit 1; }
nginx -c "$ETC/nginx.conf" -e "$LOG/nginx-error.log" -g 'daemon off;' >> "$LOG/nginx-stdout.log" 2>&1 &
for _ in $(seq 1 20); do [ -f "$RUN/nginx.pid" ] && break; sleep 0.5; done
[ -f "$RUN/nginx.pid" ] || { log "BLAD: nginx nie wystartowal (logs/nginx-error.log)"; tail -5 "$LOG/nginx-error.log" 2>/dev/null; exit 1; }

log "adres strony: $SITE_URL (port kontenera $PORT), PHP $PHP_VERSION"
log "HOSTING WWW READY"

# ---- konsola panelu (stdin) ----
help_txt() { echo "[WWW] polecenia: status | sql <zapytanie> | backup | php/composer/git/ls/... (dowolne polecenie powloki w katalogu www) | stop"; }
while true; do
  if read -r -t 2 line; then
    line="${line%$'\r'}"
    case "$line" in
      stop|exit|quit) cleanup ;;
      help|"?") help_txt ;;
      status)
        pgrep -x nginx >/dev/null && echo "[WWW] nginx: ok" || echo "[WWW] nginx: BRAK"
        pgrep -f "php-fpm: master" >/dev/null && echo "[WWW] php-fpm $PHP_VERSION: ok" || echo "[WWW] php-fpm: BRAK"
        [ "$DB_ENABLED" != 1 ] || { pgrep -x mariadbd >/dev/null && echo "[WWW] mariadb: ok" || echo "[WWW] mariadb: BRAK"; }
        [ "$REDIS_ENABLED" != 1 ] || { pgrep -x redis-server >/dev/null && echo "[WWW] redis: ok" || echo "[WWW] redis: BRAK"; } ;;
      sql\ *) mariadb "${MYSQL_ARGS[@]}" -uroot -p"$ROOT_PASS" -e "${line#sql }" 2>&1 ;;
      backup)
        f="$BACKUPS/db-$(date +%Y%m%d-%H%M%S).sql.gz"
        mariadb-dump "${MYSQL_ARGS[@]}" -uroot -p"$ROOT_PASS" --single-transaction --databases hosting 2>/dev/null | gzip > "$f"
        echo "[WWW] kopia bazy: $f ($(du -h "$f" | cut -f1))" ;;
      "") ;;
      *) ( cd "$SITE" && timeout 600 bash -c "$line" 2>&1 ) ;;
    esac
  fi
  for p in nginx; do pgrep -x "$p" >/dev/null || { log "UWAGA: $p przestal dzialac - zatrzymuje serwer"; cleanup; }; done
done
