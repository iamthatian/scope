#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"

if (( $# != 1 && $# != 3 )); then
  echo "Usage: $0 <local-library-root>" >&2
  echo "   or: $0 <notes.sqlite> <tasks.sqlite> <journal.sqlite>" >&2
  echo "Explicit database paths support separate app-group and app-container locations." >&2
  exit 64
fi
run_root=$(mktemp -d /tmp/haru-v3-dryrun.XXXXXX)
chmod 700 "$run_root"
cleanup_run_root() {
  /bin/rm -rf "$run_root"
}
trap cleanup_run_root EXIT HUP INT TERM

if (( $# == 1 )); then
  source_root=${1:A}
  notes_db="$source_root/Notes/notes.sqlite"
  tasks_db="$source_root/Tasks/tasks.sqlite"
  journal_db="$source_root/Journal/journal.sqlite"
else
  notes_db=${1:A}
  tasks_db=${2:A}
  journal_db=${3:A}
fi

source_database_for() {
  case "$1" in
    Notes) echo "$notes_db" ;;
    Tasks) echo "$tasks_db" ;;
    Journal) echo "$journal_db" ;;
    *) return 64 ;;
  esac
}

table_for_domain() {
  case "$1" in
    Notes) echo notes ;;
    Tasks) echo tasks ;;
    Journal) echo entries ;;
    *) return 64 ;;
  esac
}

report_snapshot() {
  local domain=$1 database=$2 table=$3 access=${4:-readonly}
  local -a sqlite_flags
  sqlite_flags=(-readonly)
  [[ "$access" == writable ]] && sqlite_flags=()
  local app_id schema rows revisions attached media_count media_bytes
  app_id=$(sqlite3 "${sqlite_flags[@]}" "$database" 'PRAGMA application_id;')
  schema=$(sqlite3 "${sqlite_flags[@]}" "$database" 'PRAGMA user_version;')
  read -r rows revisions attached < <(sqlite3 "${sqlite_flags[@]}" -separator ' ' "$database" \
    "SELECT count(*),coalesce(sum(revision),0),coalesce(sum(instr(data,'haru-file:')>0),0) FROM $table;")
  media_count=0
  media_bytes=0
  if [[ $(sqlite3 "${sqlite_flags[@]}" "$database" "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='media');") == 1 ]]; then
    read -r media_count media_bytes < <(sqlite3 "${sqlite_flags[@]}" -separator ' ' "$database" \
      'SELECT count(*),coalesce(sum(length(payload)),0) FROM media;')
  fi
  echo "domain=$domain app_id=$app_id schema=$schema rows=$rows revision_sum=$revisions embedded_refs=$attached media_rows=$media_count media_bytes=$media_bytes"
}

conservation_stats() {
  local database=$1 table=$2 access=${3:-readonly} rows revisions references media_count media_bytes
  local -a sqlite_flags
  sqlite_flags=(-readonly)
  [[ "$access" == writable ]] && sqlite_flags=()
  read -r rows revisions references < <(sqlite3 "${sqlite_flags[@]}" -separator ' ' "$database" \
    "SELECT count(*),coalesce(sum(revision),0),coalesce(sum((length(data)-length(replace(data,'haru-file:','')))/10),0) FROM $table;")
  media_count=0
  media_bytes=0
  if [[ $(sqlite3 "${sqlite_flags[@]}" "$database" "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='media');") == 1 ]]; then
    read -r media_count media_bytes < <(sqlite3 "${sqlite_flags[@]}" -separator ' ' "$database" \
      'SELECT count(*),coalesce(sum(length(payload)),0) FROM media;')
  fi
  echo "$rows $revisions $references $media_count $media_bytes"
}

copy_external_files() {
  local source_dir=$1 database_name=$2 target_dir=$3 file relative
  mkdir -p "$target_dir"
  while IFS= read -r file; do
    [[ -z "$file" ]] && continue
    case "${file:t}" in
      "$database_name"|"$database_name-wal"|"$database_name-shm") continue ;;
    esac
    relative=${file#$source_dir/}
    mkdir -p "$target_dir/${relative:h}"
    cp -p "$file" "$target_dir/$relative"
  done < <(/usr/bin/find "$source_dir" -type f -print)
}

external_stats() {
  local source_dir=$1 database_name=$2 file bytes total=0 count=0
  while IFS= read -r file; do
    [[ -z "$file" ]] && continue
    case "${file:t}" in
      "$database_name"|"$database_name-wal"|"$database_name-shm") continue ;;
    esac
    bytes=$(/usr/bin/stat -f '%z' "$file")
    total=$((total + bytes))
    count=$((count + 1))
  done < <(/usr/bin/find "$source_dir" -type f -print)
  echo "$count $total"
}

echo "Dry-run uses private temporary copies and removes them on exit."
for domain in Notes Tasks Journal; do
  table=$(table_for_domain "$domain")
  source_db=$(source_database_for "$domain")
  source_dir=${source_db:h}
  database_name=${source_db:t}
  if [[ ! -f "$source_db" ]]; then
    echo "Missing source database for $domain" >&2
    exit 1
  fi
  if [[ $(/usr/bin/head -c 16 "$source_db") != 'SQLite format 3' ]]; then
    echo "$domain is SQLCipher-encrypted. Use the signed Haru app's --dry-run-v3 path so the database key stays in Keychain-backed app memory." >&2
    exit 1
  fi
  backup_dir="$run_root/$domain/backup"
  work_dir="$run_root/$domain/work"
  mkdir -p "$backup_dir" "$work_dir"
  chmod 700 "$run_root/$domain" "$backup_dir" "$work_dir"
  backup_db="$backup_dir/$database_name"
  work_db="$work_dir/$database_name"

  source_version=$(sqlite3 -readonly "$source_db" 'PRAGMA user_version;')
  expected_app_id=102
  [[ "$domain" == Tasks ]] && expected_app_id=101
  [[ "$domain" == Journal ]] && expected_app_id=103
  source_app_id=$(sqlite3 -readonly "$source_db" 'PRAGMA application_id;')
  if [[ "$source_app_id" != "$expected_app_id" ]]; then
    echo "Refusing unexpected $domain database identity $source_app_id" >&2
    exit 1
  fi

  echo "Before $domain $(report_snapshot "$domain" "$source_db" "$table")"
  sqlite3 -readonly "$source_db" ".backup '$backup_db'"
  chmod 600 "$backup_db"
  integrity=$(sqlite3 "$backup_db" 'PRAGMA integrity_check;')
  [[ "$integrity" == ok ]] || { echo "Backup integrity failed for $domain" >&2; exit 1; }
  report_snapshot "$domain" "$backup_db" "$table" > "$backup_dir/summary.txt"
  copy_external_files "$source_dir" "$database_name" "$backup_dir/external"
  before_stats=$(conservation_stats "$backup_db" "$table")
  source_external=$(external_stats "$source_dir" "$database_name")
  backup_external=$(external_stats "$backup_dir/external" '')
  [[ "$source_external" == "$backup_external" ]] || {
    echo "External-file backup verification failed for $domain" >&2
    echo "source=$source_external backup=$backup_external" >&2
    exit 1
  }

  cp -p "$backup_db" "$work_db"
  chmod 600 "$work_db"
  cargo run --quiet --locked --offline -p haru-storage --example v3_dry_run -- "$domain" "$work_db"
  after=$(report_snapshot "$domain" "$work_db" "$table" writable)
  echo "After $domain $after"
  after_stats=$(conservation_stats "$work_db" "$table" writable)
  if [[ "$after_stats" != "$before_stats" ]]; then
    echo "Migration changed row/revision/attachment conservation totals for $domain" >&2
    echo "before=$before_stats after=$after_stats" >&2
    exit 1
  fi
  after_schema=$(sqlite3 -readonly "$work_db" 'PRAGMA user_version;')
  [[ "$after_schema" == 16 ]] || { echo "Schema 16 not reached for $domain" >&2; exit 1; }

  checkpoint="$work_db.pre-upgrade-v${source_version}-to-v16.checkpoint"
  if (( source_version > 0 && source_version < 16 )); then
    [[ -f "$checkpoint" ]] || { echo "Missing verified checkpoint for $domain" >&2; exit 1; }
    [[ $(sqlite3 -readonly "$checkpoint" 'PRAGMA integrity_check;') == ok ]] || {
      echo "Checkpoint integrity failed for $domain" >&2
      exit 1
    }
    echo "Checkpoint verified for $domain"
  fi
done

echo "PASS dry-run only. No source database was opened for writing. Private temporary copies were removed."
