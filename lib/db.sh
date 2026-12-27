#!/usr/bin/env bash
set -Eeuo pipefail

DB_CLI="${DB_CLI:-mariadb}"
DB_DUMP="${DB_DUMP:-mariadb-dump}"

db_ident_valid() { [[ "$1" =~ ^[a-zA-Z0-9_]{1,48}$ ]]; }
db_sql_quote() {
  local value="$1"
  value=${value//\\/\\\\}
  value=${value//\'/\'\'}
  printf "'%s'" "$value"
}
db_create() {
  local database="$1" username="$2" password="$3" dbq passq db_exists user_exists
  if ! db_ident_valid "$database" || ! db_ident_valid "$username"; then
    log_err "非法数据库名或用户名。"
    return 2
  fi
  dbq="\`$database\`"
  passq="$(db_sql_quote "$password")"
  if [[ "${OKKK_DRY_RUN:-0}" == 1 ]]; then
    printf '[dry-run] %s --protocol=socket -e [CREATE DATABASE/USER; SQL redacted]\n' "$DB_CLI"
    return 0
  fi
  db_exists="$("$DB_CLI" --protocol=socket -Nse "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='$database';")"
  user_exists="$("$DB_CLI" --protocol=socket -Nse "SELECT COUNT(*) FROM mysql.user WHERE User='$username' AND Host='localhost';")"
  [[ "$db_exists" == 0 && "$user_exists" == 0 ]] || {
    log_err "数据库或用户已存在，拒绝覆盖：$database / $username"
    return 1
  }
  "$DB_CLI" --protocol=socket -e "CREATE DATABASE $dbq CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
  if ! printf '%s\n' "CREATE USER '$username'@'localhost' IDENTIFIED BY $passq; GRANT ALL PRIVILEGES ON $dbq.* TO '$username'@'localhost'; FLUSH PRIVILEGES;" | "$DB_CLI" --protocol=socket; then
    "$DB_CLI" --protocol=socket -e "DROP DATABASE IF EXISTS $dbq; DROP USER IF EXISTS '$username'@'localhost'; FLUSH PRIVILEGES;" >/dev/null 2>&1 || true
    return 1
  fi
}

db_export() {
  local database="$1" destination="$2"
  db_ident_valid "$database" || {
    log_err "非法数据库名。"
    return 2
  }
  if [[ "${OKKK_DRY_RUN:-0}" == 1 ]]; then
    printf '[dry-run] %s --protocol=socket %q > %q\n' "$DB_DUMP" "$database" "$destination"
    return 0
  fi
  install -d -m 0700 "$(dirname "$destination")"
  (
    umask 077
    "$DB_DUMP" --protocol=socket --single-transaction --quick "$database" >"$destination"
  ) || return 1
  chmod 0600 "$destination"
}

db_drop() {
  local database="$1" username="$2" sql
  if ! db_ident_valid "$database" || ! db_ident_valid "$username"; then
    log_err "非法数据库名或用户名。"
    return 2
  fi
  sql="DROP DATABASE IF EXISTS \`$database\`; DROP USER IF EXISTS '$username'@'localhost'; FLUSH PRIVILEGES;"
  if [[ "${OKKK_DRY_RUN:-0}" == 1 ]]; then printf '[dry-run] %s --protocol=socket -e [DROP DATABASE/USER redacted]\n' "$DB_CLI"; else "$DB_CLI" --protocol=socket -e "$sql"; fi
}
