#!/bin/bash
# Fleet SQL test: fresh database, migrations 0001-0020 (0018, push, needs pg_net and is live only), then 0021+ twice (must re-run cleanly), then tests.sql.
# Needs PostgreSQL 16 + PostGIS 3 (Ubuntu: apt-get install postgresql-16 postgresql-16-postgis-3) and a 'postgres' superuser.
# Everything it needs is in fleet/sql; exits 1 on any failure.
HERE=$(cd "$(dirname "$0")" && pwd); REPO=$(dirname "$HERE"); BASE=${BASE:-$REPO}; fail=0
run(){ out=$(su postgres -c "psql -q -v ON_ERROR_STOP=1 -d fleet -f $1" 2>&1); rc=$?; echo "$out" | grep -E "ERROR|LINE|CONTEXT" | head -4; echo "== $(basename $1) rc=$rc"; [ $rc = 0 ] || fail=1; }
su postgres -c "dropdb --if-exists fleet; createdb fleet"
run $HERE/stub2.sql
for f in $BASE/00{01..17}_*.sql $REPO/0019_round15.sql $REPO/0020_round15b.sql; do run $f; done
for pass in 1 2; do echo "--- pass $pass"; for f in $REPO/002[1-9]_*.sql $REPO/00[3-9][0-9]_*.sql; do run $f; done; done
echo "--- tests"; out=$(su postgres -c "psql -q -t -d fleet -f $HERE/tests.sql" 2>&1); rc=$?
echo "$out" | grep -iE "passed|failed|error|^ *[0-9]+ \|" | tail -30; [ $rc = 0 ] || fail=1
echo "RESULT: $([ $fail = 0 ] && echo PASS || echo FAIL)"; exit $fail
