FROM ubuntu:24.04

LABEL org.opencontainers.image.source="https://github.com/KlimasTech/ptero-hosting-www" \
      org.opencontainers.image.description="Hosting www: nginx + PHP 8.2-8.5 (FPM) + MariaDB + Redis + phpMyAdmin dla Pterodactyla" \
      org.opencontainers.image.licenses="MIT" \
      maintainer="kontakt@klimastech.eu.org"

ENV DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8

# Wings startuje kazdy serwer jako uid 988 z rootfs tylko do odczytu (zapis: /home/container i /tmp),
# wiec wszystkie uslugi dzialaja bez roota, a konfiguracje generuje entrypoint.sh w /home/container.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl gnupg software-properties-common \
    && add-apt-repository -y ppa:ondrej/php \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        unzip zip git less nano procps tzdata jq rsync \
        nginx \
        mariadb-server mariadb-client \
        redis-server \
    && for v in 8.2 8.3 8.4 8.5; do \
         apt-get install -y --no-install-recommends \
           php$v-cli php$v-fpm php$v-mysql php$v-sqlite3 php$v-curl php$v-gd php$v-mbstring php$v-xml \
           php$v-zip php$v-intl php$v-imagick php$v-redis php$v-bcmath php$v-soap ; \
         [ "$v" = "8.5" ] || apt-get install -y --no-install-recommends php$v-opcache ; \
       done \
    && apt-get purge -y software-properties-common gnupg && apt-get autoremove -y \
    && rm -rf /var/lib/apt/lists/* /etc/nginx/sites-enabled/default

RUN curl -fsSL https://getcomposer.org/installer | php -- --install-dir=/usr/local/bin --filename=composer \
    && (getent group 988 >/dev/null || groupadd -g 988 pterodactyl) \
    && (getent passwd 988 >/dev/null || useradd -u 988 -g 988 -d /home/container -s /bin/bash -M pterodactyl) \
    && mkdir -p /home/container && chown 988:988 /home/container

# phpMyAdmin (najnowsza stabilna); config.inc.php to symlink do pliku generowanego przy starcie
RUN VER=$(curl -fsSL https://www.phpmyadmin.net/home_page/version.json | grep -m1 '"version"' | sed -E 's/.*"version": *"([^"]+)".*/\1/') \
    && test -n "$VER" \
    && mkdir -p /opt/phpmyadmin \
    && curl -fsSL "https://files.phpmyadmin.net/phpMyAdmin/${VER}/phpMyAdmin-${VER}-all-languages.tar.gz" \
       | tar -xz -C /opt/phpmyadmin --strip-components=1 \
    && rm -rf /opt/phpmyadmin/setup /opt/phpmyadmin/examples /opt/phpmyadmin/doc \
    && ln -s /home/container/etc/pma-config.inc.php /opt/phpmyadmin/config.inc.php \
    && echo "phpMyAdmin ${VER}"

COPY entrypoint.sh /entrypoint.sh
RUN chmod 755 /entrypoint.sh

USER 988:988
WORKDIR /home/container
CMD ["/bin/bash", "/entrypoint.sh"]
