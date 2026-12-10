FROM dhi.io/wordpress:7.1.5-debian-php8.5-fpm-dev AS certs
COPY ca-certificates/* /usr/local/share/ca-certificates/
RUN update-ca-certificates

FROM dhi.io/wordpress:7.1.5-debian-php8.5-fpm

# Copy to the source tree so that they get copied with the right user
COPY themes/ /usr/src/wordpress/wp-content/themes/
COPY plugins/* /usr/src/wordpress/wp-content/plugins/
COPY --from=certs /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
