# WordPress / Typecho PHP site template
# Placeholders are rendered by the site module after strict domain/name validation.
{{DOMAIN}} {
    root * {{DOCUMENT_ROOT}}
    encode zstd gzip
    @blocked path /xmlrpc.php /wp-config.php /.user.ini
    @uploads_php path_regexp uploads_php ^/wp-content/uploads/.*\.php$
    respond @blocked 404
    respond @uploads_php 404
    php_fastcgi unix//run/php/okkk-fpm.sock
    file_server
}
