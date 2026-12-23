# ptero-hosting-www

Jajko (egg) Pterodactyla **Hosting www**: hosting stron w jednym kontenerze, na jednym porcie HTTP. Odtwarza stos serwera WWW (nginx + PHP-FPM + MariaDB + Redis + phpMyAdmin), ale dla pojedynczej strony klienta.

- **PHP 8.2 / 8.3 / 8.4 / 8.5** do wyboru zmienną `PHP_VERSION` (pakiety Ondřeja Surý): mysqli, PDO MySQL/SQLite, gd, imagick, intl, mbstring, zip, curl, redis, bcmath, soap, exif, opcache; Composer, git.
- **nginx**: `index.php index.html`, fallback `try_files $uri $uri/ /index.html /index.php?$args =404`, blokada plików ukrytych, `.env`, `composer.json`, wykonywania PHP w `uploads/`, gzip, limit uploadu `UPLOAD_LIMIT`.
- **MariaDB** w kontenerze (tylko gniazdo unix, bez portu TCP), baza i użytkownik `hosting` (może tworzyć bazy `hosting*`); wyłączana `DB_ENABLED=0`.
- **phpMyAdmin** pod `/phpmyadmin/` (konto `root` zablokowane), **Redis** opcjonalnie (`REDIS_ENABLED=1`, gniazdo `run/redis.sock`).
- Uprawnienia: uid 988, root FS tylko do odczytu, wszystko w `/home/container`; sekrety w `.hosting-secrets` i `CREDENTIALS.txt`.
- HTTPS i własna domena: przez reverse proxy przekazujący `X-Forwarded-Proto`.

## Użycie

1. Admin → Eggs → Import → `egg-hosting-www.json` (obraz `ghcr.io/klimastech/ptero-hosting-www:latest`, przebudowywany co poniedziałek).
2. Utwórz serwer z jedną alokacją (port HTTP). Zalecane: 256–512 MB RAM (bez bazy ok. 100 MB mniej).
3. Pliki strony wgraj do `www/` (Menedżer plików lub SFTP panelu). Dane bazy: `CREDENTIALS.txt`.

## Konsola panelu

`status`, `sql <zapytanie>`, `backup` (zrzut bazy do `backups/`), `stop`; każde inne polecenie jest wykonywane w katalogu `www` (np. `composer install`, `php artisan migrate`, `git pull`).

## Zmienne

`PHP_VERSION`, `DOCROOT` (np. `public`), `PUBLIC_HOST`, `SITE_URL`, `DB_ENABLED`, `PMA_ENABLED`, `REDIS_ENABLED`, `UPLOAD_LIMIT`, `PHP_MEMORY_LIMIT`, `PHP_MAX_CHILDREN`, `INNODB_BUFFER`, `REDIS_MAXMEMORY`, `TZ`, `PHP_DISPLAY_ERRORS`.

Budowanie lokalne: `docker build -t ptero-hosting-www .`

Licencja: MIT.
