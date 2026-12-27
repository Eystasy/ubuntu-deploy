#!/usr/bin/env bats

setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export OKKK_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export OKKK_CONFIG_FILE="$BATS_TEST_TMPDIR/no-config"
  export OKKK_LOG_DIR="$BATS_TEST_TMPDIR/log"
  export OKKK_CRED_FILE="$BATS_TEST_TMPDIR/credentials"
  export SITES_DIR="$BATS_TEST_TMPDIR/sites"
  mkdir -p "$SITES_DIR"
}

@test "php-mariadb dry-run describes low-memory runtime without changing host" {
  run bash "$ROOT/okk" --dry-run --yes install php-mariadb
  [ "$status" -eq 0 ]
  [[ "$output" == *"innodb_buffer_pool_size=64M"* ]]
  [[ "$output" == *"pm.max_children=6"* ]]
  [[ "$output" == *"/run/php/okkk-fpm.sock"* ]]
}

@test "site add dry-run plans independent WordPress instance and dependencies" {
  run bash "$ROOT/okk" --dry-run site add --type wordpress --name blog-one --domain blog-one.example.com --title "Blog One" --email admin@example.com --skip-dns-check
  [ "$status" -eq 0 ]
  [[ "$output" == *"数据库 wp_blog_one"* ]]
  [[ "$output" == *"独立用户 u_blog_one"* ]]
  [[ "$output" == *"caddy fragment site-blog-one"* ]]
}

@test "database dry-run redacts generated password" {
  run bash -c 'source "$1/lib/common.sh"; source "$1/lib/db.sh"; OKKK_DRY_RUN=1; db_create wp_blog user_blog super-secret-test-password' _ "$ROOT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"SQL redacted"* ]]
  [[ "$output" != *"super-secret-test-password"* ]]
}

@test "registry writes private per-site metadata and lists the site" {
  source "$ROOT/lib/registry.sh"
  registry_site_add blog wordpress blog.example.com "My Blog" admin@example.com zh_CN wp_blog u_blog /var/www/blog
  [ -f "$SITES_DIR/blog.env" ]
  [ "$(stat -c '%a' "$SITES_DIR/blog.env")" = "600" ]
  run registry_site_list
  [ "$status" -eq 0 ]
  [[ "$output" == *"blog"* ]]
  [[ "$output" == *"blog.example.com"* ]]
}

@test "default site remove dry-run preserves registry and site data" {
  source "$ROOT/lib/registry.sh"
  registry_site_add blog wordpress blog.example.com "My Blog" admin@example.com zh_CN wp_blog u_blog /var/www/blog
  export CADDY_CONF_DIR="$BATS_TEST_TMPDIR/caddy"
  run bash "$ROOT/okk" --dry-run site remove blog
  [ "$status" -eq 0 ]
  [ -f "$SITES_DIR/blog.env" ]
  [[ "$output" == *"文件、数据库和登记均保留"* ]]
}


@test "okk resolves its repository when invoked through the install symlink" {
  ln -s "$ROOT/okk" "$BATS_TEST_TMPDIR/okk"
  run "$BATS_TEST_TMPDIR/okk" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"okk - okkk-deploy 管理命令（v1.2.0）"* ]]
}

@test "WordPress and MariaDB passwords are not passed as process arguments" {
  ! grep -q -- '--admin_password=' "$ROOT/modules/sites/wordpress.sh"
  ! grep -q -- '--dbpass=' "$ROOT/modules/sites/wordpress.sh"
  grep -q 'site_wp "$directory" eval-file "$pass_script"' "$ROOT/modules/sites/wordpress.sh"
  grep -Fq 'CREATE USER' "$ROOT/lib/db.sh"
  grep -Fq '| "$DB_CLI" --protocol=socket' "$ROOT/lib/db.sh"
}

@test "Caddy refuses to add a site when the user-owned main file lacks the import" {
  export CADDY_MAIN_FILE="$BATS_TEST_TMPDIR/Caddyfile"
  export CADDY_CONF_DIR="$BATS_TEST_TMPDIR/caddy"
  export OKKK_DRY_RUN=0
  printf '{\n}\n' > "$CADDY_MAIN_FILE"
  run bash -c 'source "$1/lib/common.sh"; source "$1/lib/caddy.sh"; caddy_add site-blog "blog.example.com { respond 200 }"' _ "$ROOT"
  [ "$status" -eq 1 ]
  [ ! -e "$CADDY_CONF_DIR/site-blog.caddy" ]
}
